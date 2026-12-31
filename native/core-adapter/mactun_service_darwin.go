//go:build darwin && !ios

package coreadapter

import (
	"bytes"
	"crypto/sha256"
	_ "embed"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
	"nodex/core-adapter/internal/mactun"
)

const (
	macTunService = mactun.ServiceID
	macTunHelper  = mactun.HelperPath
	macTunPlist   = "/Library/LaunchDaemons/" + macTunService + ".plist"
	macTunSocket  = "/var/run/" + macTunService + ".sock"
)

//go:embed scripts/mactun-install.sh
var installMacTunScript string

// 全部参数单独引用。系统仅在安装和更新助手时处理密码，程序本身不保存密码。
const authorizeMacTun = `on run argv
 set cmd to "/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/sh -c " & quoted form of (item 1 of argv) & " install"
 repeat with i from 2 to 5
  set cmd to cmd & " " & quoted form of (item i of argv)
 end repeat
 do shell script cmd with administrator privileges with prompt "Bix 需要安装或更新网络助手，用于设置本机系统代理或 TUN 模式。相同发布证书签名的后续版本可复用此次授权。"
end run`

func macTunManifest(uid int) ([]byte, error) {
	if uid <= 0 || !mactun.ValidHash(mactun.Signer()) {
		return nil, errors.New("无法识别当前用户或 Bix 签名")
	}
	return []byte(fmt.Sprintf(`<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>Label</key><string>%s</string>
<key>AssociatedBundleIdentifiers</key><array><string>io.github.zzgb.bix</string></array>
<key>ProgramArguments</key><array><string>%s</string><string>%d</string></array>
<key>ThrottleInterval</key><integer>1</integer>
<key>Sockets</key><dict><key>Control</key><dict>
<key>SockPathName</key><string>%s</string>
<key>SockPathMode</key><integer>438</integer>
</dict></dict>
<!-- publisher %s -->
</dict></plist>
`, macTunService, macTunHelper, uid, macTunSocket, mactun.Signer())), nil
}

func macTunDigest(path string) (string, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer f.Close()
	h := sha256.New()
	if _, err = io.Copy(h, f); err != nil {
		return "", err
	}
	return fmt.Sprintf("%x", h.Sum(nil)), nil
}

func macTunInstalled(manifest []byte) bool {
	for _, path := range []string{macTunPlist, macTunHelper} {
		var st unix.Stat_t
		if unix.Lstat(path, &st) != nil || st.Uid != 0 || st.Mode&unix.S_IFMT != unix.S_IFREG || st.Mode&022 != 0 {
			return false
		}
	}
	data, err := os.ReadFile(macTunPlist)
	if err != nil || !bytes.Equal(data, manifest) {
		return false
	}
	// 相同证书可签署不同构建的助手，读取标识符后需按内置签名规则复验。
	// 助手的版本独立于客户端版本，常规客户端更新无需重装助手。
	detail, err := exec.Command("/usr/bin/codesign", "-d", "--verbose=2", macTunHelper).CombinedOutput()
	if err != nil {
		return false
	}
	for _, line := range strings.Split(string(detail), "\n") {
		if value, ok := strings.CutPrefix(line, "Identifier="+macTunService+".v"); ok {
			v, err := strconv.ParseUint(value, 10, 32)
			return err == nil && v > 0 && validMacTunCode(macTunHelper, mactun.HelperRequirement(uint32(v)))
		}
	}
	return false
}

func validMacTunCode(path, requirement string) bool {
	return exec.Command("/usr/bin/codesign", "--verify", "--strict", "-R="+requirement, path).Run() == nil
}

func ensureMacTunService(executable, helper string) error {
	manifest, err := macTunManifest(os.Getuid())
	if err != nil {
		return err
	}
	if macTunInstalled(manifest) {
		return nil
	}
	// 只有首次安装、从旧版精确哈希授权迁移或修复时才显示系统授权对话框。
	requirement := mactun.HelperRequirement(mactun.Revision())
	if !validMacTunCode(executable, mactun.HostRequirement()) || !validMacTunCode(helper, requirement) {
		return errors.New("Bix 发布签名校验失败，无法安装 TUN 助手")
	}
	if info, err := os.Lstat(helper); err != nil || !info.Mode().IsRegular() || info.Mode().Perm()&0111 == 0 {
		return errors.New("缺少可执行的 nodex-mactun 助手")
	}
	digest, err := macTunDigest(helper)
	if err != nil {
		return err
	}
	out, err := exec.Command("/usr/bin/osascript", "-e", authorizeMacTun, strings.ReplaceAll(installMacTunScript, "\r\n", "\n"), helper, digest, string(manifest), requirement).CombinedOutput()
	if err != nil {
		if bytes.Contains(out, []byte("(-128)")) {
			return errors.New("已取消管理员授权")
		}
		return fmt.Errorf("安装 TUN 助手失败：%s", strings.TrimSpace(string(out)))
	}
	if !macTunInstalled(manifest) {
		return errors.New("TUN 助手安装校验失败")
	}
	return nil
}

// 首次安装或 launchd 刚载入 manifest 时，socket 可能尚未就绪；对短暂错误稍作等待。
func dialMacHelperWithRetry() (*net.UnixConn, error) {
	var last error
	for attempt := 0; attempt < 20; attempt++ {
		conn, err := dialMacHelper()
		if err == nil {
			return conn, nil
		}
		last = err
		if !errors.Is(err, syscall.ENOENT) && !errors.Is(err, syscall.ECONNREFUSED) {
			return nil, err
		}
		time.Sleep(200 * time.Millisecond)
	}
	return nil, last
}

func dialMacHelper() (*net.UnixConn, error) {
	c, err := net.DialTimeout("unix", macTunSocket, 5*time.Second)
	if err != nil {
		return nil, fmt.Errorf("无法连接 TUN 助手，请检查系统设置中的后台项目：%w", err)
	}
	conn := c.(*net.UnixConn)
	if err = mactun.CheckPeer(conn, 0); err != nil {
		conn.Close()
		return nil, err
	}
	return conn, nil
}

// 同版本与新版助手均可直接使用。只有已安装的助手较旧时才传输更新，
// 不降级、不执行从对端接收的指令，签名失败也不能自动回退到管理员安装。
func connectMacHelper() (*net.UnixConn, error) {
	executable, err := os.Executable()
	if err != nil {
		return nil, err
	}
	helper := filepath.Join(filepath.Dir(executable), "nodex-mactun")
	if err = ensureMacTunService(executable, helper); err != nil {
		return nil, err
	}
	for attempt := 0; attempt < 2; attempt++ {
		conn, err := dialMacHelperWithRetry()
		if err != nil {
			return nil, err
		}
		conn.SetDeadline(time.Now().Add(15 * time.Second))
		version, err := mactun.ReadHello(conn)
		if err != nil {
			conn.Close()
			return nil, fmt.Errorf("无法确认 TUN 助手版本：%w", err)
		}
		if version >= mactun.Revision() {
			return conn, nil
		}
		if attempt != 0 {
			conn.Close()
			return nil, errors.New("TUN 助手更新后版本不符")
		}
		err = sendMacTunUpdate(conn, helper)
		conn.Close()
		if err != nil {
			return nil, fmt.Errorf("TUN 助手更新失败：%w", err)
		}
	}
	return nil, errors.New("无法连接更新后的 TUN 助手")
}

func sendMacTunUpdate(conn *net.UnixConn, helper string) error {
	if !validMacTunCode(helper, mactun.HelperRequirement(mactun.Revision())) {
		return errors.New("助手签名无效")
	}
	file, err := os.Open(helper)
	if err != nil {
		return err
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 || info.Size() > mactun.MaxUpdate {
		return errors.New("无效的助手文件")
	}
	header := mactun.UpdateHeader(mactun.Revision(), uint32(info.Size()))
	if _, err = conn.Write(header[:]); err != nil {
		return err
	}
	if _, err = io.CopyN(conn, file, info.Size()); err != nil {
		return err
	}
	// 确认收到成功字节且对端已退出，再向 launchd 请求新进程。
	ack, err := io.ReadAll(io.LimitReader(conn, 2))
	if err != nil {
		return err
	}
	if !bytes.Equal(ack, []byte{1}) {
		return errors.New("助手未确认升级")
	}
	return nil
}
