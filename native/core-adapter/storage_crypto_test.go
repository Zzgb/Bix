package coreadapter

import (
	"bytes"
	"encoding/base64"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestCoreStateEncryptedAtRestAndLegacyMigration(t *testing.T) {
	dir := t.TempDir()
	key := base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{0x42}, 32))
	coreStorageMu.Lock()
	coreStorageAEAD = nil
	coreStorageMu.Unlock()
	configureCoreStorageKey(key)

	clear := []byte(`{"secret":"private-subscription-token","mode":"rule"}`)
	if err := writeCoreState(dir, "core-settings.json", "测试配置", clear); err != nil {
		t.Fatalf("写入加密配置失败: %v", err)
	}
	encPath := filepath.Join(dir, "core-settings.json.enc")
	sealed, err := os.ReadFile(encPath)
	if err != nil {
		t.Fatalf("未发现 .enc 文件: %v", err)
	}
	if bytes.Contains(sealed, []byte("private-subscription-token")) || strings.Contains(string(sealed), "private-subscription") {
		t.Fatal("密文文件中出现明文敏感内容")
	}
	if _, err := os.Stat(filepath.Join(dir, "core-settings.json")); !os.IsNotExist(err) {
		t.Fatal("写入密文后旧明文文件仍然存在")
	}
	got, err := readCoreState(dir, "core-settings.json")
	if err != nil || !bytes.Equal(got, clear) {
		t.Fatalf("解密读取不一致: %v", err)
	}
	// 篡改密文必须被 GCM 完整性校验拒绝。
	tampered := append([]byte(nil), sealed...)
	tampered[len(tampered)-1] ^= 0xff
	_ = os.WriteFile(encPath, tampered, 0o600)
	if _, err := readCoreState(dir, "core-settings.json"); err == nil || !strings.Contains(err.Error(), "完整性") {
		t.Fatalf("篡改密文未被拒绝: %v", err)
	}

	// 旧明文迁移：读取后写密文并删除旧 .json。
	if err := os.Remove(encPath); err != nil {
		t.Fatal(err)
	}
	legacyPath := filepath.Join(dir, "route-mode.json")
	if err := os.WriteFile(legacyPath, []byte(`{"mode":"global"}`), 0o600); err != nil {
		t.Fatal(err)
	}
	migrated, err := readCoreState(dir, "route-mode.json")
	if err != nil || string(migrated) != `{"mode":"global"}` {
		t.Fatalf("旧明文读取失败: %v", err)
	}
	if _, err := os.Stat(legacyPath); !os.IsNotExist(err) {
		t.Fatal("迁移后旧明文文件仍然存在")
	}
	encMode, err := os.ReadFile(filepath.Join(dir, "route-mode.json.enc"))
	if err != nil || bytes.Contains(encMode, []byte("global")) {
		t.Fatalf("迁移后的配置不是密文: %v", err)
	}
	if got, err := readCoreState(dir, "route-mode.json"); err != nil || string(got) != `{"mode":"global"}` {
		t.Fatalf("迁移后解密读取失败: %v", err)
	}
}

func TestCoreStateTamperOrWrongKeyRejected(t *testing.T) {
	dir := t.TempDir()
	key := base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{0x11}, 32))
	configureCoreStorageKey(key)
	if err := writeCoreState(dir, "desktop-network.json", "网络状态", []byte(`{"systemProxy":true}`)); err != nil {
		t.Fatal(err)
	}
	configureCoreStorageKey(base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{0x22}, 32)))
	if _, err := readCoreState(dir, "desktop-network.json"); err == nil {
		t.Fatal("错误密钥不应解密成功")
	}
}
