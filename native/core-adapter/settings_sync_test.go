package coreadapter

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

func completeSettingsForTest(settings CoreSettings) map[string]any {
	data, _ := json.Marshal(settings)
	var value map[string]any
	_ = json.Unmarshal(data, &value)
	delete(value, "_portsConfigured")
	// 运行日志写入设置不参与完整同步，由内核 logs.configure 独立维护。
	delete(value, "logWrite")
	delete(value, "logWriteLevel")
	delete(value, "logRetention")
	value["portsConfigured"] = settings.PortsConfigured
	return value
}

func syncForTest(t *testing.T, e *Engine, settings CoreSettings) Reply {
	t.Helper()
	return featureCall(t, e, "settings.sync", map[string]any{"settings": completeSettingsForTest(settings)})
}

func TestValidateWithIncomingSettingsDoesNotWriteOrApplyThem(t *testing.T) {
	e := featureEngine(t, "rules: ['MATCH,DIRECT']\n")
	path := filepath.Join(e.dataDir, "core-settings.json")
	before, beforeErr := os.ReadFile(path)
	settings, applied, generation := e.settings, e.appliedSettings, e.generation
	incoming := settings
	incoming.LogLevel = "debug"
	incoming.PortsConfigured = true
	incoming.Ports.Mixed = 17890
	request := map[string]any{
		"config": "rules: ['MATCH,DIRECT']\n", "includeConfig": true,
		"validationSettings": completeSettingsForTest(incoming),
	}
	reply := featureCall(t, e, "core.validate", request)
	if !reply.OK {
		t.Fatal(reply.Error)
	}
	result := reply.Data.(map[string]any)
	if result["validationSettingsApplied"] != true || !strings.Contains(result["config"].(string), "mixed-port: 17890") ||
		!strings.Contains(result["config"].(string), "log-level: debug") {
		t.Fatal("备份候选校验没有使用传入的端口和日志级别", result)
	}
	request["validationSettings"] = map[string]any{"testTimeout": 0}
	if invalid := featureCall(t, e, "core.validate", request); invalid.OK || invalid.Error.Code != "INVALID_SETTINGS" {
		t.Fatal("备份候选校验未拒绝残缺偏好", invalid)
	}
	after, afterErr := os.ReadFile(path)
	if !reflect.DeepEqual(before, after) || os.IsNotExist(beforeErr) != os.IsNotExist(afterErr) ||
		!reflect.DeepEqual(e.settings, settings) || !reflect.DeepEqual(e.appliedSettings, applied) || e.generation != generation {
		t.Fatal("校验更改了设置文件或运行中的内核")
	}
}

func TestCompleteSettingsSyncIsDesiredOnlyAndPreservesLiveConnection(t *testing.T) {
	e := featureEngine(t, "rules: ['MATCH,DIRECT']\n")
	connection := connectSocks(t, startEcho(t), e.port)
	defer connection.Close()
	applied, current, generation, hash, minimum := e.appliedSettings, e.current, e.generation, e.configHash, e.logMinimum.Load()
	selected := currentSelections()
	beforeTotalUp, beforeTotalDown := e.upBase, e.downBase
	disabled := false
	candidate := e.settings
	candidate.LogLevel = "debug"
	candidate.IPv6 = &disabled
	candidate.Overrides = map[string]any{"keep-alive-idle": 0, "etag-support": false}
	candidate.DNS = map[string]any{"fallback-filter": map[string]any{"geoip": false}}
	reply := syncForTest(t, e, candidate)
	if !reply.OK {
		t.Fatal(reply.Error)
	}
	if e.settings.LogLevel != "debug" || !e.settingsReconnectLocked() || e.settings.IPv6 == nil || *e.settings.IPv6 {
		t.Fatal("完整同步未保留待应用偏好及 false 值")
	}
	if !reflect.DeepEqual(applied, e.appliedSettings) || e.current != current || e.configHash != hash ||
		e.generation != generation || e.logMinimum.Load() != minimum || !reflect.DeepEqual(selected, currentSelections()) ||
		e.upBase != beforeTotalUp || e.downBase != beforeTotalDown {
		t.Fatal("同步改动了已应用设置、活跃过滤、实例、选择或统计基线")
	}
	assertEcho(t, connection, "after-complete-settings-sync")
	response := reply.Data.(map[string]any)
	settings := response["settings"].(map[string]any)
	if response["instanceId"] != e.instanceID || response["validationLevel"] != "structure" || response["requiresReconnect"] != true ||
		settings["portsConfigured"] != false || settings["overrides"].(map[string]any)["keep-alive-idle"] != float64(0) {
		t.Fatalf("同步响应不准确：%+v", response)
	}
	// 再次同步同一偏好幂等，不递增运行代次，也不清除既有连接。
	if second := syncForTest(t, e, e.settings); !second.OK || e.generation != generation {
		t.Fatal(second)
	}
	assertEcho(t, connection, "after-idempotent-settings-sync")
	// 空对象与 null 均为取消覆写，而 false/0 不是空；取消应用默认覆盖
	// 和 fixture 的禁用 DNS 监听后成为待重连，不能提前改动活动实例。
	candidate = applied
	candidate.DNS, candidate.Overrides = map[string]any{}, map[string]any{}
	if reply := syncForTest(t, e, candidate); !reply.OK || e.settings.DNS != nil || e.settings.Overrides != nil || !e.settingsReconnectLocked() {
		t.Fatalf("取消覆写没有恢复原始待应用设置：%+v", reply)
	}
	assertEcho(t, connection, "after-clear-settings-overrides")
}

func TestCompleteSettingsSyncRejectsMalformedWithoutWritingOrChangingConnection(t *testing.T) {
	e := featureEngine(t, "rules: ['MATCH,DIRECT']\n")
	connection := connectSocks(t, startEcho(t), e.port)
	defer connection.Close()
	initial := e.settings
	initial.SubscriptionUserAgent = "Nodex/sync-test"
	if result := syncForTest(t, e, initial); !result.OK {
		t.Fatal(result.Error)
	}
	initial = e.settings // 与完整 JSON 同步后的规范化数值类型比较，不能比较未清理的 map。
	path := filepath.Join(e.dataDir, "core-settings.json")
	before, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	applied, current, generation := e.appliedSettings, e.current, e.generation
	invalid := []func(map[string]any){
		func(v map[string]any) { delete(v, "overrides") },
		func(v map[string]any) { v["requiresReconnect"] = false },
		func(v map[string]any) { v["validationLevel"] = "full" },
		func(v map[string]any) { v["_portsConfigured"] = true },
		func(v map[string]any) { v["portsConfigured"] = nil },
		func(v map[string]any) { v["portsConfigured"] = "false" },
		func(v map[string]any) { delete(v["ports"].(map[string]any), "http") },
		func(v map[string]any) { v["ports"].(map[string]any)["mixed"] = nil },
		func(v map[string]any) { v["ports"].(map[string]any)["mixed"] = 70000 },
		func(v map[string]any) { v["logLevel"] = nil },
		func(v map[string]any) { v["testTimeout"] = 0 },
		func(v map[string]any) { v["dns"] = map[string]any{"listen": "invalid:70000"} },
		func(v map[string]any) { v["overrides"] = map[string]any{"rules": []any{}} },
	}
	for index, alter := range invalid {
		value := completeSettingsForTest(e.settings)
		alter(value)
		result := featureCall(t, e, "settings.sync", map[string]any{"settings": value})
		if result.OK {
			t.Fatalf("第%d份非法完整偏好被接受", index)
		}
		after, err := os.ReadFile(path)
		if err != nil || string(before) != string(after) || !reflect.DeepEqual(e.settings, initial) ||
			!reflect.DeepEqual(e.appliedSettings, applied) || e.current != current || e.generation != generation {
			t.Fatalf("第%d份非法同步改动了偏好文件或运行状态：%v", index, err)
		}
	}
	extra := featureCall(t, e, "settings.sync", map[string]any{"settings": completeSettingsForTest(e.settings), "apply": true})
	if extra.OK {
		t.Fatal("额外 envelope 参数未拒绝")
	}
	assertEcho(t, connection, "after-rejected-settings-sync")
	// 写入失败时内存偏好和配置文件均应保持原值。
	originalDir := e.dataDir
	blocked := filepath.Join(t.TempDir(), "not-a-directory")
	if err := os.WriteFile(blocked, []byte("fixture"), 0600); err != nil {
		t.Fatal(err)
	}
	e.dataDir = blocked
	candidate := e.settings
	candidate.SubscriptionUserAgent = "Nodex/not-committed"
	result := syncForTest(t, e, candidate)
	e.dataDir = originalDir
	after, err := os.ReadFile(path)
	if result.OK || result.Error.Code != "STORAGE_ERROR" || err != nil || string(after) != string(before) || !reflect.DeepEqual(e.settings, initial) {
		t.Fatalf("磁盘失败产生半次同步：%+v %v", result, err)
	}
	assertEcho(t, connection, "after-settings-disk-failure")
}

func TestCompleteSettingsSyncPreservesPortMarkerAndFailedApplySnapshot(t *testing.T) {
	// 用独立直连检查同步不会断流，同时让 Pick 保留一个需要跨失败应用恢复的手动选择。
	target := startEcho(t)
	source := fmt.Sprintf("proxy-groups: [{name: Pick, type: select, proxies: [DIRECT,REJECT]}]\nrules: ['DST-PORT,%d,DIRECT','MATCH,Pick']\n", target.Port)
	e := featureEngine(t, source)
	connection := connectSocks(t, target, e.port)
	defer connection.Close()
	applied, generation := e.appliedSettings, e.generation
	assertEcho(t, connection, "before-port-settings-sync")
	if reply := featureCall(t, e, "core.select", map[string]string{"group": "Pick", "name": "REJECT"}); !reply.OK {
		t.Fatal(reply.Error)
	}
	manual := e.settings
	manual.PortsConfigured = true
	manual.Ports.Mixed = e.port
	manual.LogLevel = "debug"
	if result := syncForTest(t, e, manual); !result.OK {
		t.Fatal(result.Error)
	}
	onDisk, err := loadSettings(e.dataDir)
	if err != nil || !onDisk.PortsConfigured || onDisk.Ports.Mixed != e.port {
		t.Fatalf("手动端口标志丢失：%+v %v", onDisk, err)
	}
	defaults := manual
	defaults.PortsConfigured = false
	defaults.Ports = defaultSettings().Ports
	if result := syncForTest(t, e, defaults); !result.OK {
		t.Fatal(result.Error)
	}
	onDisk, err = loadSettings(e.dataDir)
	if err != nil || onDisk.PortsConfigured || onDisk.Ports != defaultSettings().Ports || e.generation != generation || !reflect.DeepEqual(e.appliedSettings, applied) {
		t.Fatalf("默认端口标志未忠实保留：%+v %v", onDisk, err)
	}
	assertEcho(t, connection, "after-default-and-manual-port-sync")
	connection.Close()
	// 只有显式应用配置时才允许重建。失败后恢复上次生效的设置与策略组选择，
	// 不提交刚同步的 debug 偏好。
	result := featureCall(t, e, "core.start", StartOptions{Config: "proxies: [{name: Bad, type: unknown-type}]\nrules: ['MATCH,DIRECT']\n", Revision: "bad", ConfirmReconnect: true})
	if result.OK || result.Error.Code != "RELOAD_FAILED" || e.state != "running" || !reflect.DeepEqual(e.appliedSettings, applied) ||
		e.settings.LogLevel != "debug" || !e.settingsReconnectLocked() {
		t.Fatalf("失败配置恢复没有区分待应用/已应用偏好：%+v", result)
	}
	if currentSelections()["Pick"] != "REJECT" || allProxies()["Pick"] == nil {
		t.Fatal("失败配置恢复丢失原策略组选择")
	}
	featureCall(t, e, "core.select", map[string]string{"group": "Pick", "name": "DIRECT"})
	restored := connectSocks(t, startEcho(t), e.port)
	defer restored.Close()
	assertEcho(t, restored, "after-failed-apply-restored")
}
