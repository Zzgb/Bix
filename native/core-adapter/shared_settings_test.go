package coreadapter

import (
	"encoding/json"
	"testing"
)

func TestSharedSettingsIsolateEngines(t *testing.T) {
	want := appDefaults
	first := NewEngine()
	*first.settings.TCPConcurrent = !want.TCPConcurrent
	*first.settings.UnifiedDelay = !want.UnifiedDelay
	first.settings.Overrides["etag-support"] = !want.Overrides.ETagSupport

	next := NewEngine()
	if err := validateSettings(next.settings); err != nil {
		t.Fatal(err)
	}
	if next.mode != want.Mode || next.port != want.Ports.Mixed || next.settings.PortsConfigured ||
		*next.settings.TCPConcurrent != want.TCPConcurrent || *next.settings.UnifiedDelay != want.UnifiedDelay ||
		next.settings.Overrides["etag-support"] != want.Overrides.ETagSupport {
		t.Fatal("引擎之间共享了可变设置")
	}
}

func TestSharedSettingsSyncKeepsExplicitNullAndFalse(t *testing.T) {
	fields := completeSettingsForTest(defaultSettings())
	fields["tcpConcurrent"], fields["unifiedDelay"] = nil, false
	fields["overrides"] = nil
	payload, err := json.Marshal(map[string]any{"settings": fields})
	if err != nil {
		t.Fatal(err)
	}
	settings, err := decodeCompleteSettings(string(payload), defaultSettings())
	if err != nil {
		t.Fatal(err)
	}
	if settings.TCPConcurrent != nil || settings.UnifiedDelay == nil || *settings.UnifiedDelay || settings.Overrides != nil {
		t.Fatal("同步设置时默认值覆盖了显式 null 或 false")
	}
}

func TestSharedTestTimeoutBounds(t *testing.T) {
	settings := defaultSettings()
	low, high := appLimits.MinTestTimeoutMS, appLimits.MaxTestTimeoutMS
	for _, timeout := range []int{low - 1, low, high, high + 1} {
		settings.TestTimeout = timeout
		if valid := validateSettings(settings) == nil; valid != (timeout >= low && timeout <= high) {
			t.Fatalf("测速超时 %d 校验异常", timeout)
		}
	}
	settings.TestURL, settings.TestTimeout = "https://example.test/probe", low
	if url, timeout := settings.testParameters("", 0); url != settings.TestURL || timeout != low {
		t.Fatal("测速未使用已保存的地址和超时")
	}
	for _, timeout := range []int{1, high, high + 1} {
		if _, got := settings.testParameters("", timeout); got != min(timeout, high) {
			t.Fatalf("单次测速超时 %d 被错误处理为 %d", timeout, got)
		}
	}
}
