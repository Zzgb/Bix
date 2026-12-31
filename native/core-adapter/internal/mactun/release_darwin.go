//go:build darwin && !ios

package mactun

import (
	_ "embed"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"strconv"
	"strings"
)

// 发布证书指纹采用 Apple 签名要求语言的 certificate leaf 表示法。
// 编译进宿主与助手，运行时不从客户端、安装路径或配置文件获取信任锚。
//
//go:embed signer.sha1
var signer string

// 助手版本独立于客户端版本，标识助手实现及其网络依赖的兼容性。
//
//go:embed revision
var revision string

const (
	HostID     = "io.github.zzgb.nodex"
	ServiceID  = HostID + ".mactun"
	HelperPath = "/Library/PrivilegedHelperTools/" + ServiceID
	MaxUpdate  = 16 << 20
	Upgrade    = 'U'
)

func Signer() string { return strings.TrimSpace(signer) }
func Revision() uint32 {
	n, err := strconv.ParseUint(strings.TrimSpace(revision), 10, 32)
	if err != nil || n == 0 || !ValidHash(Signer()) {
		panic("TUN 助手发布信息无效")
	}
	return uint32(n)
}

func HostRequirement() string {
	return fmt.Sprintf(`identifier "%s" and certificate leaf = H"%s"`, HostID, Signer())
}

// 助手版本写入受签名保护的标识符，可用于识别已签名的旧构建。
func HelperRequirement(version uint32) string {
	return fmt.Sprintf(`identifier "%s.v%d" and certificate leaf = H"%s"`, ServiceID, version, Signer())
}

// 先返回运行中的助手版本。更新协议只传递版本、长度与文件字节，不传路径或命令。
func Hello(version uint32) [8]byte {
	msg := [8]byte{'N', 'T', 'U', 1}
	binary.BigEndian.PutUint32(msg[4:], version)
	return msg
}

func ReadHello(r io.Reader) (uint32, error) {
	var msg [8]byte
	if _, err := io.ReadFull(r, msg[:]); err != nil {
		return 0, err
	}
	version := binary.BigEndian.Uint32(msg[4:])
	if version == 0 || msg != Hello(version) {
		return 0, errors.New("TUN 助手未就绪或正在使用")
	}
	return version, nil
}

func UpdateHeader(version, size uint32) [9]byte {
	header := [9]byte{Upgrade}
	binary.BigEndian.PutUint32(header[1:5], version)
	binary.BigEndian.PutUint32(header[5:], size)
	return header
}

func ReadUpdateHeader(r io.Reader) (uint32, int64, error) {
	var msg [9]byte
	if _, err := io.ReadFull(r, msg[:]); err != nil {
		return 0, 0, err
	}
	version := binary.BigEndian.Uint32(msg[1:5])
	size := binary.BigEndian.Uint32(msg[5:])
	if msg[0] != Upgrade || version <= Revision() || size == 0 || size > MaxUpdate {
		return 0, 0, errors.New("拒绝无效或降级的 TUN 助手更新")
	}
	return version, int64(size), nil
}
