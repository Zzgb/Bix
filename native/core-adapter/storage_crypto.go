package coreadapter

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sync"
)

// 内核配置文件的静态加密：AES-256-GCM，密钥由宿主从 macOS 钥匙串派生后仅经进程环境传入内存。
// 密文格式：magic "BX1" || nonce(12) || ciphertext+tag。没有密钥的测试/非 macOS 宿主保持旧行为。
var (
	coreStorageMu   sync.RWMutex
	coreStorageAEAD cipher.AEAD
)

var coreCipherMagic = []byte{'B', 'X', '1'}

// SetCoreStorageKey 由 c-archive 桥接直接调用；setenv 在 Go 运行时启动后不可靠。
func SetCoreStorageKey(encoded string) bool { return configureCoreStorageKey(encoded) }

func initializeCoreStorageFromEnvironment() {
	encoded := os.Getenv("NODEX_CORE_STORAGE_KEY")
	_ = os.Unsetenv("NODEX_CORE_STORAGE_KEY")
	if encoded != "" {
		configureCoreStorageKey(encoded)
	}
}

func configureCoreStorageKey(encoded string) bool {
	raw, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil || len(raw) != 32 {
		return false
	}
	block, err := aes.NewCipher(raw)
	if err != nil {
		return false
	}
	aead, err := cipher.NewGCM(block)
	if err != nil {
		return false
	}
	coreStorageMu.Lock()
	coreStorageAEAD = aead
	coreStorageMu.Unlock()
	return true
}

func currentCoreStorageAEAD() cipher.AEAD {
	coreStorageMu.RLock()
	defer coreStorageMu.RUnlock()
	return coreStorageAEAD
}

func encryptCoreState(aead cipher.AEAD, clear []byte) ([]byte, error) {
	nonce := make([]byte, aead.NonceSize())
	if _, err := io.ReadFull(rand.Reader, nonce); err != nil {
		return nil, err
	}
	sealed := make([]byte, 0, len(coreCipherMagic)+len(nonce)+clearSize(clear, aead))
	sealed = append(sealed, coreCipherMagic...)
	sealed = append(sealed, nonce...)
	sealed = aead.Seal(sealed, nonce, clear, coreCipherMagic)
	return sealed, nil
}

func clearSize(clear []byte, aead cipher.AEAD) int { return len(clear) + aead.Overhead() }

func decryptCoreState(aead cipher.AEAD, data []byte) ([]byte, error) {
	head := len(coreCipherMagic) + aead.NonceSize()
	if len(data) < head+aead.Overhead() || string(data[:len(coreCipherMagic)]) != string(coreCipherMagic) {
		return nil, errors.New("本地配置密文格式无效")
	}
	nonce := data[len(coreCipherMagic):head]
	clear, err := aead.Open(nil, nonce, data[head:], coreCipherMagic)
	if err != nil {
		return nil, errors.New("本地配置密文完整性校验失败，已保留原文件")
	}
	return clear, nil
}

// migrateLegacyCoreStateFiles 在拥有密钥时把内核三个配置文件统一迁移为密文，即使本次尚未读取某个文件。
func migrateLegacyCoreStateFiles(dataDir string) {
	if currentCoreStorageAEAD() == nil {
		return
	}
	for _, name := range []string{"core-settings.json", "route-mode.json", "desktop-network.json"} {
		_, _ = readCoreState(dataDir, name)
	}
}

// readCoreState 优先读取密文 .enc；若只存在旧版明文配置，则读取后在拥有密钥时迁移为密文并删除明文。
func readCoreState(dataDir, name string) ([]byte, error) {
	encryptedPath := filepath.Join(dataDir, name+".enc")
	if sealed, err := os.ReadFile(encryptedPath); err == nil {
		aead := currentCoreStorageAEAD()
		if aead == nil {
			return nil, errors.New("配置已加密，但当前会话没有可用的解密密钥")
		}
		return decryptCoreState(aead, sealed)
	} else if !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	legacyPath := filepath.Join(dataDir, name)
	clear, err := os.ReadFile(legacyPath)
	if err != nil {
		return nil, err
	}
	if currentCoreStorageAEAD() != nil {
		if err := writeCoreState(dataDir, name, name, clear); err == nil {
			_ = os.Remove(legacyPath)
		}
	}
	return clear, nil
}

func writeCoreState(dataDir, name, label string, clear []byte) error {
	aead := currentCoreStorageAEAD()
	payload := clear
	targetName := name
	if aead != nil {
		sealed, err := encryptCoreState(aead, clear)
		if err != nil {
			return failure("STORAGE_ENCRYPT_ERROR", "加密"+label+"失败："+err.Error(), true)
		}
		payload = sealed
		targetName = name + ".enc"
	}
	file, err := os.CreateTemp(dataDir, "."+name+"-*")
	if err != nil {
		return failure("STORAGE_ERROR", "无法创建"+label+"临时文件："+err.Error(), true)
	}
	defer os.Remove(file.Name())
	if _, err = file.Write(payload); err == nil {
		err = file.Sync()
	}
	if closeErr := file.Close(); err == nil {
		err = closeErr
	}
	target := filepath.Join(dataDir, targetName)
	if err == nil {
		err = os.Chmod(file.Name(), 0o600)
	}
	if err == nil {
		err = os.Rename(file.Name(), target)
	}
	if err != nil {
		return failure("STORAGE_ERROR", fmt.Sprintf("保存%s失败：%v", label, err), true)
	}
	if aead != nil {
		_ = os.Remove(filepath.Join(dataDir, name))
	}
	return nil
}
