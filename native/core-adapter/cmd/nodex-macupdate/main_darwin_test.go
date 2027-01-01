//go:build darwin && !ios

package main

import (
	"bufio"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"nodex/core-adapter/release"
	"nodex/core-adapter/updater"
)

func TestCommitRequiresExplicitShutdown(t *testing.T) {
	for _, c := range []struct {
		line           string
		commit, hidden bool
	}{
		{"", false, false}, {"COMMIT", false, false}, {"CANCEL\n", false, false},
		{"COMMIT\n", true, false}, {"COMMIT_HIDDEN\n", true, true},
	} {
		commit, hidden := waitForExit(bufio.NewReader(strings.NewReader(c.line)), -1)
		if commit != c.commit || hidden != c.hidden {
			t.Fatalf("意外提交状态 %q", c.line)
		}
	}
}

// 使用同一目录内的临时应用验证 Launch Services 传递通知。不会启动实际客户端。
func TestAppLaunchHandshake(t *testing.T) {
	if os.Getenv("BIX_ENABLE_UPDATE_HELPER") != "1" {
		t.Skip("应用内更新安装暂未接入 UI：握手依赖 LaunchServices 拉起 fixture 应用，接入后设 BIX_ENABLE_UPDATE_HELPER=1 再启用")
	}
	for _, ready := range []bool{true, false} {
		dir := filepath.Join(t.TempDir(), "NodexTest.app")
		exe := filepath.Join(dir, "Contents/MacOS")
		if err := os.MkdirAll(exe, 0700); err != nil {
			t.Fatal(err)
		}
		plist := `<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Probe</string>
<key>CFBundleIdentifier</key><string>app.nodex.client.test.notification</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>`
		if err := os.WriteFile(filepath.Join(dir, "Contents/Info.plist"), []byte(plist), 0600); err != nil {
			t.Fatal(err)
		}
		script := "#!/bin/sh\n"
		if ready {
			script += "/usr/bin/notifyutil -p io.github.zzgb.bix.ready.$NODEX_UPDATE_READY\n"
		}
		if err := os.WriteFile(filepath.Join(exe, "Probe"), []byte(script), 0700); err != nil {
			t.Fatal(err)
		}
		if err := launch(dir, true); (err == nil) != ready {
			t.Fatalf("启动确认 %t, 错误 %v", ready, err)
		}
	}
}

func TestPrivateImage(t *testing.T) {
	dir := t.TempDir()
	data := []byte("DMG fixture")
	p := packageInfo{Path: filepath.Join(dir, "test.dmg"), Size: int64(len(data))}
	hash := sha256.Sum256(data)
	p.SHA256 = hex.EncodeToString(hash[:])
	if err := os.WriteFile(p.Path, data, 0600); err != nil {
		t.Fatal(err)
	}
	if err := privateImage(filepath.Join(dir, "ok"), p); err != nil {
		t.Fatal(err)
	}
	if err := privateImage(filepath.Join(dir, "ok"), p); err == nil {
		t.Fatal("覆盖了已有文件")
	}
	data[0] ^= 1
	if err := os.WriteFile(p.Path, data, 0600); err != nil {
		t.Fatal(err)
	}
	if err := privateImage(filepath.Join(dir, "bad"), p); err == nil {
		t.Fatal("接受了被修改的文件")
	}
}

func TestSwapAndRollback(t *testing.T) {
	for _, mode := range []string{"success", "launchFailure", "changed", "missing", "rollbackFailure"} {
		t.Run(mode, func(t *testing.T) {
			root := t.TempDir()
			live, next := filepath.Join(root, "Nodex.app"), filepath.Join(root, "stage", "Nodex.app")
			for path, id := range map[string]string{live: "old", next: "new"} {
				if err := os.MkdirAll(path, 0700); err != nil {
					t.Fatal(err)
				}
				if err := os.WriteFile(filepath.Join(path, "version"), []byte(id), 0600); err != nil {
					t.Fatal(err)
				}
			}
			current, err := os.Stat(live)
			if err != nil {
				t.Fatal(err)
			}
			if mode == "changed" {
				current, _ = os.Stat(next)
			}
			if mode == "missing" {
				if err := os.Rename(next, next+".gone"); err != nil {
					t.Fatal(err)
				}
			}
			var started []string
			keep, err := replaceAndLaunch(live, next, current, func(app string) error {
				data, e := os.ReadFile(filepath.Join(app, "version"))
				if e != nil {
					t.Fatal(e)
				}
				started = append(started, string(data))
				if mode == "rollbackFailure" {
					if e := os.Rename(app, app+".unavailable"); e != nil {
						t.Fatal(e)
					}
					return errors.New("故障注入")
				}
				if mode == "launchFailure" && string(data) == "new" {
					return errors.New("故障注入")
				}
				return nil
			})
			want := map[string][]string{"success": {"new"}, "launchFailure": {"new", "old"}, "changed": nil, "missing": {"old"}, "rollbackFailure": {"new"}}
			if !reflect.DeepEqual(started, want[mode]) || (err == nil) != (mode == "success") || keep != (mode == "rollbackFailure") {
				t.Fatalf("启动序列 %v, 保留 %v, 错误 %v", started, keep, err)
			}
			if mode == "success" || mode == "rollbackFailure" {
				live = next
			}
			if data, err := os.ReadFile(filepath.Join(live, "version")); err != nil || string(data) != "old" {
				t.Fatal("旧包丢失")
			}
		})
	}
}

// 可选的真机集成测试仅使用本地已签名的正式镜像，在独立目录模拟旧构建，不启动或修改已安装的应用。
func TestSignedDMG(t *testing.T) {
	image := os.Getenv("NODEX_TEST_DMG")
	if image == "" {
		t.Skip("未提供本机架构的已签名 DMG")
	}
	read := func(file string) []byte {
		data, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		return data
	}
	dir := t.TempDir()
	cache := filepath.Join(dir, "updates")
	if err := os.Mkdir(cache, 0700); err != nil {
		t.Fatal(err)
	}
	data := read(image)
	hash := sha256.Sum256(data)
	digest := hex.EncodeToString(hash[:])
	if err := os.WriteFile(filepath.Join(cache, digest+".dmg"), data, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(cache, "pending-manifest.json"), read(os.Getenv("NODEX_TEST_MANIFEST")), 0600); err != nil {
		t.Fatal(err)
	}
	cfg := read(os.Getenv("NODEX_UPDATE_CONFIG_FILE"))
	if !json.Valid(cfg) {
		t.Fatal("更新公钥配置无效")
	}
	prev, build := updater.PublicConfigBase64, release.Current.Build
	defer func() { updater.PublicConfigBase64 = prev; release.Current.Build = build }()
	updater.PublicConfigBase64 = base64.StdEncoding.EncodeToString(cfg)
	release.Current.Build = 1
	p, err := verifiedPackage(request{Directory: dir, SHA256: digest})
	if err != nil {
		t.Fatal(err)
	}
	next := filepath.Join(dir, "Nodex.app")
	if err := stagePackage(dir, next, p); err != nil {
		t.Fatal(err)
	}
	if verifyBundle(next, "v2000.0101.000001") == nil {
		t.Fatal("版本不匹配")
	}
	release.Current.Build = 1 << 50
	if _, err := verifiedPackage(request{Directory: dir, SHA256: digest}); err == nil {
		t.Fatal("接受了降级")
	}
	if err := os.WriteFile(filepath.Join(next, "Contents", "Info.plist"), []byte("changed"), 0600); err != nil {
		t.Fatal(err)
	}
	if verifySignature(next) == nil {
		t.Fatal("未拒绝篡改的签名")
	}
}
