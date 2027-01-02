package coreadapter

import (
	"container/list"
	"strings"
)

const (
	debugLogs = iota
	infoLogs
	warningLogs
	errorLogs
	unknownLogs
)

// 未知等级共用最后一个桶，不能用新的等级名称不断创建新的配额。
// 该配额只约束磁盘日志文件；内存运行日志按全局保留条数统一淘汰。
var logLimits = [...]int{3000, 1000, 500, 500, 200}

// 运行日志全局保留条数允许的范围与默认值。
const (
	minLogRetention     = 30
	maxLogRetention     = 256
	defaultLogRetention = maxLogRetention
)

func logBucket(level string) int {
	switch strings.ToLower(strings.TrimSpace(level)) {
	case "debug":
		return debugLogs
	case "info":
		return infoLogs
	case "warn", "warning":
		return warningLogs
	case "error":
		return errorLogs
	default:
		return unknownLogs
	}
}

type logHistory struct {
	ordered list.List
	lastID  uint64
}

// 每次写入 O(1)；超出保留条数由 trim 统一淘汰最旧记录，不再按等级分桶。
func (h *logHistory) add(record LogRecord) LogRecord {
	h.lastID++
	record.ID = h.lastID
	h.ordered.PushBack(record)
	return record
}

// 全局保留条数（30～256）：超出上限时从时间最前的记录开始淘汰。
func (h *logHistory) trim(capacity int) {
	for h.ordered.Len() > capacity {
		h.ordered.Remove(h.ordered.Front())
	}
}

func (h *logHistory) clear() {
	// 游标只前进，使清除前的分页读取不会命中新日志。
	*h = logHistory{lastID: h.lastID}
}

type logPage struct {
	Rows    []LogRecord `json:"rows"`
	Through uint64      `json:"through"`
	Next    uint64      `json:"next"`
	More    bool        `json:"more"`
}

// through 固定第一次请求看到的末尾。并发追加和淘汰都不会导致分页重复或追不上写入。
func (h *logHistory) page(after, through uint64, limit int) logPage {
	if through == 0 || through > h.lastID {
		through = h.lastID
	}
	result := logPage{Rows: make([]LogRecord, 0, min(limit, h.ordered.Len())), Through: through, Next: after}
	for node := h.ordered.Front(); node != nil; node = node.Next() {
		record := node.Value.(LogRecord)
		if record.ID <= after {
			continue
		}
		if record.ID > through {
			break
		}
		if len(result.Rows) == limit {
			result.More = true
			break
		}
		result.Rows = append(result.Rows, record)
		result.Next = record.ID
	}
	return result
}
