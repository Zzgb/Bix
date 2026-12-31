package coreadapter

import (
	"bytes"
	"cmp"
	"errors"
	"net"
	"sort"
	"strings"
	"time"

	"github.com/gofrs/uuid/v5"
	"github.com/metacubex/mihomo/tunnel/statistic"
)

const connectionPageDefaultSize = 100
const connectionPageMaxSize = 100

type connectionQuery struct {
	Tab        string `json:"tab"`
	Search     string `json:"search"`
	Sort       string `json:"sort"`
	Descending bool   `json:"descending"`
	Page       int    `json:"page"`
	PageSize   int    `json:"pageSize"`
}

type connectionPage struct {
	InstanceID string             `json:"instanceId"`
	SampledAt  string             `json:"sampledAt"`
	Active     int                `json:"active"`
	Closed     int                `json:"closed"`
	Matched    int                `json:"matched"`
	Page       int                `json:"page"`
	PageSize   int                `json:"pageSize"`
	Rows       []ConnectionRecord `json:"rows"`
}

// 只对当前页构造跨进程传输的数据。排序键在同一次采样中固定，避免计数器持续增长打乱顺序。
func (e *Engine) connectionPageLocked(payload string) (connectionPage, error) {
	var query connectionQuery
	result := connectionPage{InstanceID: e.instanceID, SampledAt: time.Now().UTC().Format(time.RFC3339Nano), PageSize: connectionPageDefaultSize, Rows: []ConnectionRecord{}}
	if err := decodePayload(payload, &query); err != nil {
		return result, err
	}
	if (query.Tab != "active" && query.Tab != "closed") || query.Page < 0 || query.PageSize < 0 || len(query.Search) > 1024 {
		return result, failure("INVALID_REQUEST", "连接筛选参数无效", false)
	}
	pageSize := query.PageSize
	if pageSize == 0 {
		pageSize = connectionPageDefaultSize
	}
	if pageSize > connectionPageMaxSize {
		pageSize = connectionPageMaxSize
	}
	result.PageSize = pageSize
	switch query.Sort {
	case "time", "traffic", "upload", "download":
	default:
		return result, failure("INVALID_REQUEST", "连接排序字段无效", false)
	}
	terms := strings.Fields(strings.ToLower(query.Search))
	type entry struct {
		info *statistic.TrackerInfo
		key  int64
	}
	var filtered []entry
	add := func(info *statistic.TrackerInfo) {
		if len(terms) != 0 {
			row := connectionRecord(info)
			s := strings.ToLower(strings.Join([]string{
				row.Source, row.Destination, row.DestinationHost, row.DestinationAddress,
				row.Process, row.Network, row.Inbound, row.Rule, row.Chain, row.Outbound,
			}, " "))
			for _, term := range terms {
				if !strings.Contains(s, term) {
					return
				}
			}
		}
		key := info.Start.UnixNano()
		switch query.Sort {
		case "traffic":
			key = info.UploadTotal.Load() + info.DownloadTotal.Load()
		case "upload":
			key = info.UploadTotal.Load()
		case "download":
			key = info.DownloadTotal.Load()
		}
		filtered = append(filtered, entry{info, key})
	}
	if e.state == "running" {
		statistic.DefaultManager.Range(func(t statistic.Tracker) bool {
			if info := t.Info(); info != nil && info.Metadata != nil {
				result.Active++
				if query.Tab == "active" {
					add(info)
				}
			}
			return true
		})
	}
	// 最近请求中可能包含长连接。关闭状态以 Mihomo 活动表为准，首页只列出前 500 个 UUID。
	for _, info := range e.recentRequests.trackers() {
		if statistic.DefaultManager.Get(info.UUID.String()) == nil {
			result.Closed++
			if query.Tab == "closed" {
				add(info)
			}
		}
	}
	sort.Slice(filtered, func(i, j int) bool {
		a, b := filtered[i], filtered[j]
		order := cmp.Compare(a.key, b.key)
		if order == 0 {
			return bytes.Compare(a.info.UUID[:], b.info.UUID[:]) < 0
		}
		if query.Descending {
			return order > 0
		}
		return order < 0
	})
	result.Matched = len(filtered)
	if len(filtered) != 0 {
		result.Page = min(query.Page, (len(filtered)-1)/pageSize)
		start := result.Page * pageSize
		for _, item := range filtered[start:min(start+pageSize, len(filtered))] {
			result.Rows = append(result.Rows, connectionRecord(item.info))
		}
	}
	return result, nil
}

// 仅关闭界面所见内核实例内的一个 UUID。自然结束的连接可安全重复请求，不影响其他连接。
func (e *Engine) closeConnectionLocked(payload string) (any, error) {
	var options struct {
		ID         string `json:"id"`
		InstanceID string `json:"instanceId"`
	}
	if err := decodePayload(payload, &options); err != nil {
		return nil, err
	}
	id, err := uuid.FromString(options.ID)
	if err != nil || id.String() != options.ID {
		return nil, failure("INVALID_REQUEST", "连接标识无效", false)
	}
	if options.InstanceID == "" || options.InstanceID != e.instanceID {
		return nil, failure("STALE_OPERATION", "内核实例已切换，请刷新连接列表", false)
	}
	if e.state == "running" {
		if t := statistic.DefaultManager.Get(options.ID); t != nil {
			e.recentRequests.observe(t.Info())
			if err := t.Close(); err != nil && !errors.Is(err, net.ErrClosed) {
				return nil, failure("CLOSE_FAILED", "未能关闭所选连接", true)
			}
		}
	}
	return map[string]bool{"closed": true}, nil
}
