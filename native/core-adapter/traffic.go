package coreadapter

import (
	"fmt"
	"time"

	"github.com/metacubex/mihomo/tunnel/statistic"
)

const (
	trafficInterval = 15 * time.Second
	trafficDate     = "2006-01-02"
)

type trafficAmount struct {
	Upload   int64 `json:"upload"`
	Download int64 `json:"download"`
}

type trafficDay struct {
	Date string `json:"date"`
	trafficAmount
}

type trafficHistory map[string]map[string]trafficAmount

func (history trafficHistory) add(profile, date string, delta trafficAmount) {
	if history[profile] == nil {
		history[profile] = make(map[string]trafficAmount)
	}
	value := history[profile][date]
	value.Upload += delta.Upload
	value.Download += delta.Download
	history[profile][date] = value
}

func (history trafficHistory) prune(cutoff string) bool {
	changed := false
	for profile, days := range history {
		for date := range days {
			if date < cutoff {
				delete(days, date)
				changed = true
			}
		}
		if len(days) == 0 {
			delete(history, profile)
		}
	}
	return changed
}

type trafficStore struct {
	RetentionDays int            `json:"retentionDays"`
	Profiles      trafficHistory `json:"profiles"`
}

type trafficResult struct {
	RetentionDays int               `json:"retentionDays"`
	Today         string            `json:"today"`
	Rows          []trafficDay      `json:"rows"`
	// Profiles 列出本地仍保有流量记录的全部订阅标识（含已删除订阅），供界面识别历史数据。
	Profiles  []string           `json:"profiles,omitempty"`
	Breakdown *trafficBreakdown `json:"breakdown,omitempty"`
}

type trafficRecorder struct {
	profile string
	last    trafficAmount
	pending trafficHistory
	details trafficDetails
	stop    chan struct{}
	zoneID  string
	zone    *time.Location
}

func validTrafficProfile(profile string) bool {
	return profile != "" && len(profile) <= 128
}

func (recorder *trafficRecorder) sample(now time.Time, totals trafficAmount) {
	delta := trafficAmount{
		Upload:   max(0, totals.Upload-recorder.last.Upload),
		Download: max(0, totals.Download-recorder.last.Download),
	}
	recorder.last = totals
	if !validTrafficProfile(recorder.profile) || (delta.Upload == 0 && delta.Download == 0) {
		return
	}
	if recorder.pending == nil {
		recorder.pending = make(trafficHistory)
	}
	recorder.pending.add(recorder.profile, now.Format(trafficDate), delta)
}

func (e *Engine) sampleTrafficLocked(now time.Time) {
	if e.traffic.profile == "" {
		return
	}
	totals, shards := trafficCounters.take(statistic.DefaultManager)
	e.traffic.sample(now, totals)
	if e.traffic.details == nil {
		e.traffic.details = make(trafficDetails)
	}
	period := trafficPeriod{e.traffic.profile, now.Format(trafficDate)}
	for _, rows := range shards {
		e.traffic.details.merge(period, rows)
	}
}

func (e *Engine) trafficNowLocked() time.Time {
	now := time.Now()
	if e.traffic.zone != nil {
		return now.In(e.traffic.zone)
	}
	return now
}

// 手机上的 Go time.Local 默认为 UTC。宿主提供设备时区及无法载入地区规则时的偏移量。
func (e *Engine) setTrafficTimeZoneLocked(payload string) (any, error) {
	var options struct {
		Name   string `json:"name"`
		Offset int    `json:"offset"`
	}
	if err := decodePayload(payload, &options); err != nil {
		return nil, err
	}
	if options.Name == "" || len(options.Name) > 128 || options.Offset < -86_400 || options.Offset > 86_400 {
		return nil, failure("INVALID_REQUEST", "统计时区无效", false)
	}
	if e.traffic.zoneID == options.Name {
		_, currentOffset := e.trafficNowLocked().Zone()
		if currentOffset == options.Offset {
			return map[string]bool{"updated": true}, nil
		}
	}
	zone, err := time.LoadLocation(options.Name)
	if err != nil {
		zone = time.FixedZone(options.Name, options.Offset)
	}
	e.sampleTrafficLocked(e.trafficNowLocked())
	e.traffic.zoneID, e.traffic.zone = options.Name, zone
	_, _ = e.updateTrafficLocked(e.trafficNowLocked(), nil, false, nil)
	return map[string]bool{"updated": true}, nil
}

// 订阅切换前提交旧计数；同配置复用连接时仅切换统计归属。
func (e *Engine) startTrafficLocked(profile string) {
	if !validTrafficProfile(profile) || e.traffic.profile == profile {
		return
	}
	e.stopTrafficLocked()
	e.traffic.last, _ = trafficCounters.take(statistic.DefaultManager)
	e.traffic.profile = profile
	stop := make(chan struct{})
	e.traffic.stop = stop
	go e.recordTraffic(stop, e.trafficNowLocked())
}

func trafficSampleTime(now, observed, midnight time.Time) time.Time {
	// 午夜触发的最后一次结算属于刚结束的日期。
	if now.Location() == observed.Location() && !now.Before(midnight) && now.Sub(midnight) < trafficInterval && observed.Before(midnight) {
		return midnight.Add(-time.Nanosecond)
	}
	return now
}

func (e *Engine) recordTraffic(stop chan struct{}, observed time.Time) {
	for {
		year, month, day := observed.Date()
		midnight := time.Date(year, month, day+1, 0, 0, 0, 0, observed.Location())
		next := observed.Add(trafficInterval)
		if midnight.Before(next) {
			next = midnight
		}
		timer := time.NewTimer(time.Until(next))
		select {
		case <-stop:
			timer.Stop()
			return
		case <-timer.C:
		}
		e.mu.Lock()
		if e.traffic.stop != stop {
			e.mu.Unlock()
			return
		}
		now := e.trafficNowLocked()
		e.sampleTrafficLocked(trafficSampleTime(now, observed, midnight))
		if len(e.traffic.pending) > 0 || now.Format(trafficDate) != observed.Format(trafficDate) {
			_, _ = e.updateTrafficLocked(now, nil, false, nil)
		}
		e.mu.Unlock()
		observed = now
	}
}

func (e *Engine) stopTrafficLocked() {
	if e.traffic.stop != nil {
		close(e.traffic.stop)
		e.traffic.stop = nil
	}
	now := e.trafficNowLocked()
	e.sampleTrafficLocked(now)
	e.traffic.profile = ""
	if len(e.traffic.pending) > 0 {
		_, _ = e.updateTrafficLocked(now, nil, false, nil)
	}
}

func (e *Engine) trafficCommandLocked(method, payload string) (trafficResult, error) {
	var options struct {
		ProfileIDs    []string `json:"profileIds"`
		Days          int      `json:"days"`
		Page          int      `json:"page"`
		RetentionDays *int     `json:"retentionDays"`
		All           bool     `json:"all"`
	}
	if err := decodePayload(payload, &options); err != nil {
		return trafficResult{}, err
	}
	if options.Days < 0 || options.Days > appLimits.MaxTrafficRetentionDays || options.Page < 0 {
		return trafficResult{}, failure("INVALID_REQUEST", "流量统计区间或页码无效", false)
	}
	clear := method == "traffic.clear"
	if clear && len(options.ProfileIDs) == 0 && !options.All {
		return trafficResult{}, failure("INVALID_REQUEST", "请先选择需清空的订阅", false)
	}
	if clear && options.All {
		options.ProfileIDs = nil
	}
	for _, profile := range options.ProfileIDs {
		if !validTrafficProfile(profile) {
			return trafficResult{}, failure("INVALID_REQUEST", "订阅标识无效", false)
		}
	}
	if method != "traffic.retention" {
		options.RetentionDays = nil
	} else if options.RetentionDays == nil || *options.RetentionDays < 1 || *options.RetentionDays > appLimits.MaxTrafficRetentionDays {
		return trafficResult{}, failure("INVALID_REQUEST", fmt.Sprintf("流量保存天数必须为 1～%d 天", appLimits.MaxTrafficRetentionDays), false)
	}
	now := e.trafficNowLocked()
	e.sampleTrafficLocked(now)
	result, err := e.updateTrafficLocked(now, options.ProfileIDs, clear, options.RetentionDays)
	if err != nil || method != "traffic.get" || options.Days == 0 {
		return result, err
	}
	// 排行统计按需读取，与设置、备份及旧版客户端隔离。多天聚合与排序期间
	// 不占用内核生命周期锁，读事务内重新取同一版本的日汇总，防止并发清空后出现旧总额。
	// 未指定 profileIds（nil）表示全部历史订阅：使用汇总阶段列出的本地全部记录标识。
	rankingProfiles := options.ProfileIDs
	if rankingProfiles == nil {
		rankingProfiles = result.Profiles
	}
	if len(rankingProfiles) == 0 {
		// 没有可排行历史时仍按保留天数夹取区间，与 readTrafficRanking 返回的 days 保持一致。
		result.Breakdown = paginateTraffic(make(trafficEntries), min(options.Days, result.RetentionDays), options.Page)
		return result, nil
	}
	directory := trafficDirectory(e.dataDir)
	e.mu.Unlock()
	defer e.mu.Lock()
	return readTrafficRanking(directory, now, rankingProfiles, options.Days, options.Page)
}
