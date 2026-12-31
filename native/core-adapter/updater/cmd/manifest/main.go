// 离线发布工具。私钥文件只保存在发布机，客户端只包含公钥。
package main

import (
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"os"
	"time"

	"nodex/core-adapter/release"
	"nodex/core-adapter/updater"
)

func main() {
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func run() error {
	mode := flag.String("mode", "sign", "keygen 或 sign")
	keyPath := flag.String("key", "", "离线 Ed25519 私钥路径")
	keyID := flag.String("key-id", "release-1", "公钥标识")
	packagePath := flag.String("package", "", "已完成平台签名的安装包")
	packageURL := flag.String("url", "", "安装包 HTTPS 下载地址")
	platform := flag.String("platform", "windows", "windows/android/linux/macos")
	arch := flag.String("arch", "amd64", "amd64/arm64")
	version := flag.String("version", release.Current.Display, "展示版本号")
	build := flag.Int64("build", release.Current.Build, "递增的构建号")
	publisher := flag.String("publisher", "", "签名者标识，Windows 为证书发布者，Android 为证书 SHA-256，macOS 为 nodex-standalone 或原 Team ID")
	packageID := flag.String("package-id", "com.nodex", "Android applicationId 或 macOS Bundle ID（macOS 默认 io.github.zzgb.nodex）")
	output := flag.String("out", "", "输出签名清单路径")
	notes := flag.String("notes", "", "更新说明")
	flag.Parse()
	if *keyPath == "" {
		return fmt.Errorf("必须指定 -key；私钥不得放入版本库")
	}
	if *mode == "keygen" {
		pub, private, err := ed25519.GenerateKey(rand.Reader)
		if err != nil {
			return err
		}
		// O_EXCL 防止误覆盖已发布的信任密钥。
		file, err := os.OpenFile(*keyPath, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
		if err != nil {
			return err
		}
		_, err = file.WriteString(base64.StdEncoding.EncodeToString(private))
		closeErr := file.Close()
		if err != nil {
			return err
		}
		if closeErr != nil {
			return closeErr
		}
		encoded, _ := json.Marshal(map[string]string{*keyID: base64.StdEncoding.EncodeToString(pub)})
		fmt.Println(string(encoded))
		return nil
	}
	if *mode != "sign" || *packagePath == "" || *packageURL == "" || *output == "" || *version == "" || *build < 2 {
		return fmt.Errorf("签名需要 -package -url -out -version -build（至少2）")
	}
	switch *platform {
	case "windows":
		if *publisher == "" {
			return fmt.Errorf("Windows 更新必须指定与系统签名一致的 -publisher")
		}
	case "android", "linux":
	case "macos":
		if *arch != "amd64" && *arch != "arm64" {
			return fmt.Errorf("macOS 更新的架构必须是 amd64 或 arm64")
		}
		packageIDProvided := false
		flag.Visit(func(option *flag.Flag) {
			if option.Name == "package-id" {
				packageIDProvided = true
			}
		})
		if !packageIDProvided {
			*packageID = "io.github.zzgb.nodex"
		}
		if err := updater.ValidateMacOSReleaseIdentity(*publisher, *packageID); err != nil {
			return err
		}
	default:
		return fmt.Errorf("平台必须是 windows、android、linux 或 macos")
	}
	rawKey, err := os.ReadFile(*keyPath)
	if err != nil {
		return err
	}
	private, err := base64.StdEncoding.DecodeString(string(rawKey))
	if err != nil || len(private) != ed25519.PrivateKeySize {
		return fmt.Errorf("私钥无效")
	}
	file, err := os.Open(*packagePath)
	if err != nil {
		return err
	}
	defer file.Close()
	hash := sha256.New()
	size, err := io.Copy(hash, file)
	if err != nil {
		return err
	}
	now := time.Now().UTC()
	manifest := updater.Manifest{SchemaVersion: 1, Product: "nodex", Channel: "stable", Platform: *platform, Arch: *arch, Version: *version, Build: *build, PublishedAt: now, ExpiresAt: now.AddDate(0, 3, 0), PackageURL: *packageURL, Size: size, SHA256: hex.EncodeToString(hash.Sum(nil)), PublisherIdentity: *publisher, PackageID: *packageID, Notes: *notes}
	payload, err := json.Marshal(manifest)
	if err != nil {
		return err
	}
	envelope := map[string]string{"keyId": *keyID, "payload": base64.StdEncoding.EncodeToString(payload), "signature": base64.StdEncoding.EncodeToString(ed25519.Sign(private, payload))}
	encoded, err := json.MarshalIndent(envelope, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(*output, encoded, 0644)
}
