package coreadapter

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"sync"
	"testing"
)

func TestLogFileQuotasIncludeHostAndBothCoreFiles(t *testing.T) {
	// Windows 宿主的启动日志单独占用各等级的配额。
	var host [len(logLimits)]int
	if runtime.GOOS == "windows" {
		host[infoLogs], host[warningLogs], host[errorLogs] = 20, 50, 50
	}
	for kind, maximum := range [...]int{3000, 1000, 500, 500, 200} {
		if got := perCoreLogFileLimit(kind)*2 + host[kind]; got != maximum {
			t.Fatalf("等级 %d 的文件合计配额 %d，应为 %d", kind, got, maximum)
		}
	}
}

func TestLogHistoryKeepsLatestWithinGlobalRetention(t *testing.T) {
	var history logHistory
	levels := [...]string{"debug", "info", "warning", "error", "future"}
	for n := 0; n < 600; n++ {
		history.add(LogRecord{Level: levels[n%len(levels)], Time: "same", Message: strconv.Itoa(n)})
	}
	history.trim(256)
	page := history.page(0, 0, 1000)
	if len(page.Rows) != 256 || page.More {
		t.Fatalf("全局保留条数不正确: %d", len(page.Rows))
	}
	for i, record := range page.Rows {
		want := 600 - 256 + i
		if i > 0 && record.ID <= page.Rows[i-1].ID || record.Message != strconv.Itoa(want) {
			t.Fatalf("淘汰或顺序错误: %+v", record)
		}
	}
}

func TestLogPagesKeepSnapshotBoundaryAcrossAppendAndClear(t *testing.T) {
	engine := &Engine{dataDir: t.TempDir()}
	for n := 0; n < 290; n++ {
		engine.logs.add(LogRecord{Level: "info", Message: strconv.Itoa(n)})
	}
	read := func(after, through uint64) logPage {
		t.Helper()
		got, err := engine.invoke("logs.get", fmt.Sprintf(`{"pageSize":999,"after":%d,"through":%d}`, after, through))
		if err != nil {
			t.Fatal(err)
		}
		return got.(logPage)
	}
	first := read(0, 0)
	engine.logs.add(LogRecord{Level: "warning", Message: "后到"})
	second := read(first.Next, first.Through)
	last := read(second.Next, first.Through)
	if len(first.Rows) != 128 || !first.More || first.Next != 128 || len(second.Rows) != 128 || second.Rows[0].ID != 129 || last.More || len(last.Rows) != 34 || last.Next != 290 {
		t.Fatalf("分页边界不正确 %v/%v/%v", first.Next, second.Next, last.Next)
	}
	engine.logs.clear()
	engine.logs.add(LogRecord{Level: "error", Message: "新窗口"})
	if old := read(first.Next, first.Through); old.More || len(old.Rows) != 0 {
		t.Fatal("清空前游标读到了新记录", old)
	}
	if got := read(0, 0); len(got.Rows) != 1 || got.Rows[0].ID <= first.Through {
		t.Fatal("清空后的序号被复用", got)
	}
}

func TestLogFilesEnforceRetentionAcrossMigrationAndSharedHosts(t *testing.T) {
	directory := t.TempDir()
	logDir := filepath.Join(directory, "logs")
	if err := os.Mkdir(logDir, 0700); err != nil {
		t.Fatal(err)
	}
	var legacy bytes.Buffer
	for i := 0; i < 350; i++ {
		fmt.Fprintf(&legacy, "{\"level\":\"warn\",\"message\":\"%d\"}\n", i)
	}
	legacy.WriteString("{partial")
	for _, name := range []string{"core.log", "core.log.1"} {
		if err := os.WriteFile(filepath.Join(logDir, name), legacy.Bytes(), 0600); err != nil {
			t.Fatal(err)
		}
	}
	first, second := &Engine{dataDir: directory}, &Engine{dataDir: directory}
	for _, engine := range []*Engine{first, second} {
		engine.applyLogSettings(defaultSettings())
		if err := engine.initializeLogFiles(); err != nil {
			t.Fatal(err)
		}
	}
	total := func() (counts [len(logLimits)]int) {
		for _, name := range []string{"core.log", "core.log.1"} {
			file, err := os.Open(filepath.Join(logDir, name))
			if err != nil {
				t.Fatal(err)
			}
			scanner := bufio.NewScanner(file)
			for scanner.Scan() {
				var record LogRecord
				if err := json.Unmarshal(scanner.Bytes(), &record); err != nil {
					t.Fatal(err)
				}
				counts[logBucket(record.Level)]++
			}
			if err := scanner.Err(); err != nil {
				t.Fatal(err)
			}
			file.Close()
		}
		return counts
	}
	if got := total(); got[warningLogs] != perCoreLogFileLimit(warningLogs)*2 {
		t.Fatalf("旧版本文件未按级别裁剪: %+v", got)
	}
	var wg sync.WaitGroup
	for _, engine := range []*Engine{first, second} {
		wg.Go(func() {
			for i := 0; i < 290; i++ {
				engine.appendLog("warn", "并行警告")
				engine.appendLog("error", "并行错误")
			}
		})
	}
	wg.Wait()
	if first.logFileError != "" || second.logFileError != "" {
		t.Fatal(first.logFileError, second.logFileError)
	}
	got := total()
	for _, kind := range []int{warningLogs, errorLogs} {
		if got[kind] > perCoreLogFileLimit(kind)*2 || got[kind] < perCoreLogFileLimit(kind) {
			t.Fatalf("共享目录中的分级配额不正确: %+v", got)
		}
	}
}

func TestLogFilesLateRecordCannotRecreateRemovedFiles(t *testing.T) {
	engine := &Engine{dataDir: t.TempDir()}
	engine.applyLogSettings(defaultSettings())
	if err := engine.initializeLogFiles(); err != nil {
		t.Fatal(err)
	}
	for _, path := range []string{filepath.Join(engine.dataDir, "logs", "core.log"), filepath.Join(engine.dataDir, ".core-log.lock")} {
		if err := os.Remove(path); err != nil {
			t.Fatal(err)
		}
		engine.appendLog("debug", "迟到的事件")
		if _, err := os.Stat(path); !os.IsNotExist(err) {
			t.Fatalf("迟到日志重建文件 %s: %v", path, err)
		}
	}
}

func TestConfigureLoggingAndAppendHonorWriteSwitch(t *testing.T) {
	engine := &Engine{dataDir: t.TempDir(), settings: defaultSettings()}
	engine.applyLogSettings(engine.settings)
	for _, request := range [...]string{`{"retention":20}`, `{"retention":300}`, `{"level":"verbose"}`} {
		if _, err := engine.invoke("logs.configure", request); err == nil {
			t.Fatalf("非法日志设置未被拒绝: %s", request)
		}
	}
	if _, err := engine.invoke("logs.configure", `{"retention":30}`); err != nil {
		t.Fatal(err)
	}
	if engine.settings.LogRetention != 30 || int(engine.logRetention.Load()) != 30 {
		t.Fatal("保留条数未生效", engine.settings.LogRetention)
	}
	for n := 0; n < 40; n++ {
		if _, err := engine.invoke("logs.append", fmt.Sprintf(`{"level":"info","message":"应用事件 %d"}`, n)); err != nil {
			t.Fatal(err)
		}
	}
	if page := engine.logs.page(0, 0, 100); len(page.Rows) != 30 || page.Rows[0].Message != "应用事件 10" {
		t.Fatalf("保留条数未淘汰最旧记录: %d", len(page.Rows))
	}
	if _, err := engine.invoke("logs.configure", `{"enabled":false}`); err != nil {
		t.Fatal(err)
	}
	reply, err := engine.invoke("logs.append", `{"level":"info","message":"静默事件"}`)
	if err != nil {
		t.Fatal(err)
	}
	if result := reply.(map[string]any); result["written"] != false {
		t.Fatal("关闭写入后 logs.append 应返回 written=false", reply)
	}
	before := engine.logs.ordered.Len()
	if _, err := engine.invoke("logs.append", `{"level":"info","message":"静默事件2"}`); err != nil {
		t.Fatal(err)
	}
	if engine.logs.ordered.Len() != before {
		t.Fatal("关闭写入后不应新增记录")
	}
	if _, err := engine.invoke("logs.configure", `{"enabled":true,"level":"warning"}`); err != nil {
		t.Fatal(err)
	}
	if _, err := engine.invoke("logs.append", `{"level":"info","message":"低等级"}`); err != nil {
		t.Fatal(err)
	}
	if _, err := engine.invoke("logs.append", `{"level":"warning","message":"高等级"}`); err != nil {
		t.Fatal(err)
	}
	page := engine.logs.page(0, 0, 100)
	if page.Rows[len(page.Rows)-1].Message != "高等级" {
		t.Fatalf("写入等级过滤不正确: %v", page.Rows)
	}
	// 历史与磁盘数据里的 warn 写法必须按警告级处理，不能因查不到映射落到零值而被过滤。
	engine.appendLog("warn", "短写警告")
	engine.appendLog("  ERROR ", "大写错误")
	page = engine.logs.page(0, 0, 100)
	if got := page.Rows[len(page.Rows)-2:]; got[0].Message != "短写警告" || got[1].Message != "大写错误" {
		t.Fatalf("warn 与大小写写法未按等级保留: %v", got)
	}
}
