package coreadapter

import (
	"encoding/json"
	"fmt"
	"net/url"
	"regexp"
	"strings"
	"sync"
	"time"

	"github.com/metacubex/mihomo/log"
)

var logURL = regexp.MustCompile(`(?i)[a-z][a-z0-9+.-]*://[^\s"'<>]+`)
var logSecret = regexp.MustCompile(`(?i)\b(authorization|password|passwd|token|secret|uuid|client-key)([[:space:]]*[:=][[:space:]]*)(?:(?:bearer|basic)[ \t]+)?(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[^,;[:space:]]+)`)
var subscriptionTokenPath = regexp.MustCompile(`(?i)(/(?:subscription|subscribe|sub|client/subscribe|s)/)[^/?#]+`)

func redactLog(message string) string {
	if len(message) > 8000 {
		message = message[:8000]
	}
	message = logURL.ReplaceAllStringFunc(message, func(value string) string {
		parsed, err := url.Parse(value)
		if err != nil || parsed.Hostname() == "" {
			return strings.SplitN(value, "://", 2)[0] + "://"
		}
		switch strings.ToLower(parsed.Scheme) {
		case "http", "https", "tcp", "udp", "tls", "quic", "h3":
			// 路径和端口能定位失败的测试请求。分享链接、HTTP 身份信息和
			// 订阅令牌不属于请求路径诊断；订阅下载本身还会在来源处处理私有 URL。
			parsed.User = nil
			parsed.Fragment = ""
			if loc := subscriptionTokenPath.FindStringSubmatchIndex(parsed.EscapedPath()); loc != nil {
				return parsed.Scheme + "://" + parsed.Host + parsed.EscapedPath()[:loc[3]]
			}
			query := parsed.Query()
			for key := range query {
				switch strings.ToLower(key) {
				case "token", "access_token", "refresh_token", "api_key", "apikey", "key", "secret", "password", "passwd", "signature", "sig", "auth":
					query.Del(key)
					parsed.RawQuery = query.Encode()
				}
			}
			return parsed.String()
		default:
			// 节点分享 URI 可以把整段认证配置放在 authority 中。
			return parsed.Scheme + "://"
		}
	})
	return logSecret.ReplaceAllString(message, "${1}${2}***")
}

var logPumpOnce sync.Once

func redactedLogRecord(level, message string) LogRecord {
	message = redactLog(message)
	if len(message) > 2000 {
		message = message[:2000]
	}
	return LogRecord{Level: level, Message: message}
}

// 只合并订阅通道中已经到达的事件，不引入定时器、后台滞留或额外的丢弃队列。
// 切换引擎时先写完上一宿主的记录，不跨宿主、目录复用文件描述符。
func drainCoreLogs(events <-chan log.Event, activeOwner func() *Engine) {
	const maxBatch = 32
	records := make([]LogRecord, 0, maxBatch)
	for first := range events {
		owner := activeOwner()
		handle := func(event log.Event) {
			if owner == nil {
				return
			}
			if event.LogLevel == log.INFO && (strings.HasPrefix(event.Payload, "[TCP] ") || strings.HasPrefix(event.Payload, "[UDP] ")) {
				owner.scheduleRequestObservation()
			}
			if strings.HasPrefix(event.Payload, "[DNS] ") {
				if row, ok := dnsTransportObservation(event.Payload, time.Now()); ok {
					row.scope = owner.dnsScope.Load()
					if row.scope != nil {
						owner.appendDNSRecord(row)
					}
				}
			}
			if int32(event.LogLevel) >= owner.logMinimum.Load() {
				records = append(records, redactedLogRecord(strings.ToLower(event.Type()), event.Payload))
			}
		}
		handle(first)
		// 唯一消费者，缓冲区中已有的事件可直接读取，无需等待更多事件。
		for i := 0; i < maxBatch-1 && len(events) > 0 && owner == activeOwner(); i++ {
			handle(<-events)
		}
		if len(records) != 0 {
			owner.appendLogBatch(records)
			clear(records)
			records = records[:0]
		}
	}
}

func installLogPump(e *Engine) {
	// Mihomo 是进程级单例。同步订阅后由单个读取者分发事件，
	// 避免重建 Engine 时遗漏首次解析，或旧宿主重复写入 DNS 和日志事件。
	installDNSRecorder(e)
	logPumpOnce.Do(func() {
		go drainCoreLogs(mihomoLogSubscription(), dnsRecorderOwner.Load)
	})
}

func (e *Engine) appendLog(level, message string) {
	e.appendLogBatch([]LogRecord{redactedLogRecord(level, message)})
}

// 写入等级的比较序：与内核等级一致，兼容磁盘与历史数据里的 warn 写法，
// 未知等级按信息级处理。不能直接查等级映射表，未知写法会落到零值（debug）而被误过滤。
func logLevelRank(level string) int32 {
	switch strings.ToLower(strings.TrimSpace(level)) {
	case "debug":
		return int32(log.DEBUG)
	case "info":
		return int32(log.INFO)
	case "warn", "warning":
		return int32(log.WARNING)
	case "error":
		return int32(log.ERROR)
	case "silent":
		return int32(log.SILENT)
	default:
		return int32(log.INFO)
	}
}

// 磁盘与内存使用相同的写入顺序。等待文件写入时释放 logMu，避免阻塞内存分页读取。
// 写入开关关闭时丢弃全部记录；低于最低写入等级的记录不进入内存和磁盘；
// 内存只保留全局最近 retention 条，超出时淘汰时间最前的记录。
func (e *Engine) appendLogBatch(records []LogRecord) {
	if !e.logWriteEnabled.Load() {
		return
	}
	e.logWriteMu.Lock()
	defer e.logWriteMu.Unlock()
	e.logMu.Lock()
	minimum := e.logWriteMinimum.Load()
	written := records[:0]
	for i := range records {
		if logLevelRank(records[i].Level) < minimum {
			continue
		}
		records[i].Time = time.Now().UTC().Format(time.RFC3339Nano)
		records[i] = e.logs.add(records[i])
		written = append(written, records[i])
	}
	e.logs.trim(int(e.logRetention.Load()))
	e.logMu.Unlock()
	err := e.writeLogRecordsLocked(written)
	e.logMu.Lock()
	defer e.logMu.Unlock()
	if err != nil {
		e.logFileError = "日志文件写入失败，内存日志和已有服务继续运行"
	} else {
		e.logFileError = ""
	}
}

func (e *Engine) readLogs(payload string) (any, error) {
	var request struct {
		PageSize int    `json:"pageSize"`
		After    uint64 `json:"after"`
		Through  uint64 `json:"through"`
	}
	if err := decodePayload(payload, &request); err != nil {
		return nil, err
	}
	e.logMu.Lock()
	defer e.logMu.Unlock()
	if request.PageSize <= 0 {
		// 未请求分页时返回日志数组。
		return e.logs.page(0, 0, e.logs.ordered.Len()).Rows, nil
	}
	return e.logs.page(request.After, request.Through, min(request.PageSize, 128)), nil
}

// 与批量追加保持一致的加锁顺序。先清文件，清理失败时仍能在内存里查看原记录。
func (e *Engine) clearLogs() (any, error) {
	e.logWriteMu.Lock()
	defer e.logWriteMu.Unlock()
	if err := e.clearLogFilesLocked(); err != nil {
		return nil, failure("LOG_CLEAR_FAILED", "日志文件清理失败，已保留尚未删除的日志", true)
	}
	e.logMu.Lock()
	removed := e.logs.ordered.Len()
	e.logs.clear()
	e.logMu.Unlock()
	return map[string]any{"cleared": true, "removed": removed}, nil
}

// logs.configure：热修改运行日志写入开关、最低写入等级与保留条数，并持久化到核心设置。
// 只修改这三项，不触发配置校验或重连。
func (e *Engine) configureLoggingLocked(payload string) (any, error) {
	var request struct {
		Enabled   *bool   `json:"enabled"`
		Level     *string `json:"level"`
		Retention *int    `json:"retention"`
	}
	if err := decodePayload(payload, &request); err != nil {
		return nil, err
	}
	if request.Level != nil {
		if _, ok := mihomoLogLevel(*request.Level); !ok {
			return nil, failure("INVALID_SETTINGS", "不支持的日志写入等级", false)
		}
	}
	if request.Retention != nil && (*request.Retention < minLogRetention || *request.Retention > maxLogRetention) {
		return nil, failure("INVALID_SETTINGS", fmt.Sprintf("日志保留条数必须在 %d～%d 条之间", minLogRetention, maxLogRetention), false)
	}
	candidate := e.settings
	previousRetention := candidate.LogRetention
	if request.Enabled != nil {
		candidate.LogWrite = *request.Enabled
	}
	if request.Level != nil {
		candidate.LogWriteLevel = strings.ToLower(strings.TrimSpace(*request.Level))
	}
	if request.Retention != nil {
		candidate.LogRetention = *request.Retention
	}
	// 空载荷只是回读当前值，值未变化时不重写设置文件。
	changed := candidate.LogWrite != e.settings.LogWrite ||
		candidate.LogWriteLevel != e.settings.LogWriteLevel ||
		candidate.LogRetention != e.settings.LogRetention
	if changed {
		data, err := json.Marshal(candidate)
		if err != nil {
			return nil, failure("INVALID_SETTINGS", "无法编码日志设置", false)
		}
		if err := writeSettings(e.dataDir, data); err != nil {
			return nil, err
		}
		e.settings = candidate
		e.applyLogSettings(candidate)
	}
	if candidate.LogRetention != previousRetention {
		e.logMu.Lock()
		e.logs.trim(candidate.LogRetention)
		e.logMu.Unlock()
	}
	return map[string]any{
		"enabled":   candidate.LogWrite,
		"level":     candidate.LogWriteLevel,
		"retention": candidate.LogRetention,
	}, nil
}

// logs.append：应用层事件写入运行日志（通知、订阅同步结果等），与内核日志共用脱敏和保留策略。
// 写入开关关闭时静默不记录，调用方可据此在界面上反馈。
func (e *Engine) appendAppLog(payload string) (any, error) {
	var request struct {
		Level   string `json:"level"`
		Message string `json:"message"`
	}
	if err := decodePayload(payload, &request); err != nil {
		return nil, err
	}
	message := strings.TrimSpace(request.Message)
	if message == "" {
		return nil, failure("INVALID_REQUEST", "缺少日志内容", false)
	}
	level := strings.ToLower(strings.TrimSpace(request.Level))
	if level == "" {
		level = "info"
	}
	if _, ok := mihomoLogLevel(level); !ok {
		return nil, failure("INVALID_REQUEST", "不支持的日志等级", false)
	}
	if !e.logWriteEnabled.Load() {
		return map[string]any{"written": false}, nil
	}
	e.appendLog(level, message)
	return map[string]any{"written": true}, nil
}
