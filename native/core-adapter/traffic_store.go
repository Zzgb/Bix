package coreadapter

import (
	"encoding/binary"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"time"

	bolt "github.com/metacubex/bbolt"
	"github.com/rogpeppe/go-internal/lockedfile"
)

var (
	trafficRoot         = []byte("traffic.v1")
	trafficSummaryKey   = []byte("summary")
	errTrafficData      = errors.New("invalid traffic history")
	errTrafficUnchanged = errors.New("traffic summary unchanged")
)

func trafficDirectory(directory string) string {
	// Apple 界面宿主与系统 VPN 扩展使用不同的核心目录，共享统计。
	if runtime.GOOS == "darwin" || runtime.GOOS == "ios" {
		switch filepath.Base(directory) {
		case "Core-validation", "Core-tunnel":
			return filepath.Dir(directory)
		}
	}
	return directory
}

func withTrafficDB(directory string, readOnly bool, work func(*bolt.DB) error) error {
	// Windows 提权交接和 Apple 扩展切换期间可能有两个宿主并存。
	// 宿主通过文件锁协调迁移，按需打开数据库，空闲时释放占用。
	unlock, err := lockedfile.MutexAt(filepath.Join(directory, ".traffic.lock")).Lock()
	if err != nil {
		return err
	}
	defer unlock()
	db, err := bolt.Open(filepath.Join(directory, "traffic-history.db"), 0600, &bolt.Options{
		Timeout: 2 * time.Second, ReadOnly: readOnly,
	})
	if err != nil {
		return err
	}
	defer db.Close()
	return work(db)
}

func decodeTrafficStore(raw []byte) (trafficStore, error) {
	var store trafficStore
	if json.Unmarshal(raw, &store) != nil || store.RetentionDays < 1 || store.RetentionDays > appLimits.MaxTrafficRetentionDays || store.Profiles == nil {
		return trafficStore{}, errTrafficData
	}
	return store, nil
}

// 日汇总与保留天数在同一事务中迁移。缺少来源的数据归为未识别流量。
// 一旦有事务提交过的汇总就不再导入 JSON，即使进程在清理旧文件前退出也不会重复计数。
func loadTrafficStore(root *bolt.Bucket, legacy string) (trafficStore, bool, error) {
	if raw := root.Get(trafficSummaryKey); raw != nil {
		store, err := decodeTrafficStore(raw)
		return store, false, err
	}
	raw, err := os.ReadFile(legacy)
	if errors.Is(err, os.ErrNotExist) {
		return trafficStore{RetentionDays: appDefaults.TrafficRetentionDays, Profiles: make(trafficHistory)}, true, nil
	}
	if err != nil {
		return trafficStore{}, false, err
	}
	store, err := decodeTrafficStore(raw)
	return store, true, err
}

// 每个订阅、每个自然日一个明细桶。值为上下行各 8 字节及可选的应用名。
// 热门域名只更新自己的键，不在每个采样周期读写数月的明细。
func addTrafficEntries(bucket *bolt.Bucket, rows trafficEntries) error {
	for name, entry := range rows {
		key := []byte(":" + name)
		raw := bucket.Get(key)
		if raw == nil && name != "" && name != trafficOther && bucket.Sequence() >= trafficNamesPerDay {
			name = trafficOther
			key = []byte(":" + name)
			raw = bucket.Get(key)
		}
		amount := entry.trafficAmount
		label := entry.label
		if name == trafficOther {
			label = ""
		}
		if raw != nil {
			if len(raw) < 16 {
				return errTrafficData
			}
			amount.Upload += int64(binary.BigEndian.Uint64(raw))
			amount.Download += int64(binary.BigEndian.Uint64(raw[8:]))
			if label == "" {
				label = string(raw[16:])
			}
		} else if name != "" && name != trafficOther {
			if _, err := bucket.NextSequence(); err != nil {
				return err
			}
		}
		value := make([]byte, 16, 16+len(label))
		binary.BigEndian.PutUint64(value, uint64(amount.Upload))
		binary.BigEndian.PutUint64(value[8:], uint64(amount.Download))
		if err := bucket.Put(key, append(value, label...)); err != nil {
			return err
		}
	}
	return nil
}

func (e *Engine) updateTrafficLocked(now time.Time, profiles []string, clear bool, retention *int) (trafficResult, error) {
	recorder := &e.traffic
	oldest := now.AddDate(0, 0, 1-appLimits.MaxTrafficRetentionDays).Format(trafficDate)
	recorder.pending.prune(oldest)
	for period := range recorder.details {
		if period.date < oldest {
			delete(recorder.details, period)
		}
	}
	directory := trafficDirectory(e.dataDir)
	legacy := filepath.Join(directory, "traffic-history.json")
	var store trafficStore
	err := withTrafficDB(directory, false, func(db *bolt.DB) error {
		var initialized bool
		err := db.Update(func(tx *bolt.Tx) error {
			root, err := tx.CreateBucketIfNotExists(trafficRoot)
			if err != nil {
				return err
			}
			store, initialized, err = loadTrafficStore(root, legacy)
			changed := initialized
			if err != nil {
				return err
			}
			if retention != nil && *retention != store.RetentionDays {
				store.RetentionDays = *retention
				changed = true
			}
			for profile, days := range recorder.pending {
				for date, increment := range days {
					store.Profiles.add(profile, date, increment)
					changed = true
				}
			}
			cutoff := now.AddDate(0, 0, 1-store.RetentionDays).Format(trafficDate)
			pruned := store.Profiles.prune(cutoff)
			if clear {
				if len(profiles) == 0 {
					store.Profiles = make(trafficHistory)
				} else {
					for _, profile := range profiles {
						delete(store.Profiles, profile)
					}
				}
			}
			// 只在确有裁剪或清空时遍历桶名，删除前先退出迭代器。
			if pruned || clear {
				var stale [][]byte
				if err := root.ForEachBucket(func(key []byte) error {
					if len(key) <= 10 {
						return errTrafficData
					}
					if _, ok := store.Profiles[string(key[10:])][string(key[:10])]; !ok {
						stale = append(stale, append([]byte(nil), key...))
					}
					return nil
				}); err != nil {
					return err
				}
				for _, key := range stale {
					if err := root.DeleteBucket(key); err != nil {
						return err
					}
				}
			}
			for period, rows := range recorder.details {
				if _, ok := store.Profiles[period.profile][period.date]; !ok {
					continue
				}
				bucket, err := root.CreateBucketIfNotExists([]byte(period.date + period.profile))
				if err != nil {
					return err
				}
				if err := addTrafficEntries(bucket, rows); err != nil {
					return err
				}
			}
			if !changed && !pruned && !clear && len(recorder.details) == 0 {
				// 读设置或切换排行页时没有增量，无需提交空事务并强制刷盘。
				return errTrafficUnchanged
			}
			raw, err := json.Marshal(store)
			if err != nil {
				return err
			}
			return root.Put(trafficSummaryKey, raw)
		})
		if err == errTrafficUnchanged {
			return nil
		}
		if err == nil && initialized {
			if info, statErr := os.Lstat(legacy); statErr == nil && info.Mode().IsRegular() {
				_ = os.Remove(legacy)
			}
		}
		return err
	})
	if err != nil {
		return trafficResult{}, failure("TRAFFIC_STORAGE", "无法读取或保存流量统计", true)
	}
	// 仅在总量和明细同时提交后释放增量。磁盘写入失败可在下一次完整重试。
	recorder.pending = nil
	recorder.details = nil
	return aggregateTraffic(store, now, profiles), nil
}

func aggregateTraffic(store trafficStore, now time.Time, profiles []string) trafficResult {
	result := trafficResult{RetentionDays: store.RetentionDays, Today: now.Format(trafficDate), Rows: []trafficDay{}}
	for id := range store.Profiles {
		result.Profiles = append(result.Profiles, id)
	}
	sort.Strings(result.Profiles)
	// profiles 为 nil 表示不限定订阅：聚合本地全部历史记录（含已删除订阅）。显式空切片仍表示不选任何订阅。
	if profiles == nil {
		profiles = result.Profiles
	}
	aggregated := make(map[string]trafficAmount)
	seen := make(map[string]bool, len(profiles))
	for _, profile := range profiles {
		if seen[profile] {
			continue
		}
		seen[profile] = true
		for date, amount := range store.Profiles[profile] {
			value := aggregated[date]
			value.Upload += amount.Upload
			value.Download += amount.Download
			aggregated[date] = value
		}
	}
	for date, amount := range aggregated {
		result.Rows = append(result.Rows, trafficDay{Date: date, trafficAmount: amount})
	}
	sort.Slice(result.Rows, func(i, j int) bool { return result.Rows[i].Date > result.Rows[j].Date })
	return result
}
