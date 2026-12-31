//go:build darwin && !ios

package main

// #include <notify.h>
// #include <stdlib.h>
import "C"

import (
	"crypto/rand"
	"encoding/hex"
	"errors"
	"os/exec"
	"time"
	"unsafe"
)

var unconfirmed = errors.New("新版仍在运行，但未确认启动，已保留旧应用")

// open 默认会在请求交给系统后立即返回。使用 -W 等待退出，同时等待 JS 收到首个核心快照。
// 新版提前退出则回滚；确认启动后只结束等待工具，不向客户端发信号。
func launch(app string, hidden bool) error {
	var bytes [16]byte
	if _, err := rand.Read(bytes[:]); err != nil {
		return err
	}
	id := hex.EncodeToString(bytes[:])
	name := C.CString("io.github.zzgb.nodex.ready." + id)
	defer C.free(unsafe.Pointer(name))
	var token, changed C.int
	if C.notify_register_check(name, &token) != C.NOTIFY_STATUS_OK {
		return errors.New("无法监听应用启动通知")
	}
	defer C.notify_cancel(token)
	// 注册后的首次检查必定返回变更，先消费初始状态。
	if C.notify_check(token, &changed) != C.NOTIFY_STATUS_OK {
		return invalid
	}
	args := []string{"-n", "-W", "--env", "NODEX_UPDATE_READY=" + id}
	if hidden {
		args = append(args, "-g", "-j")
	}
	cmd := exec.Command("/usr/bin/open", append(args, app)...)
	if err := cmd.Start(); err != nil {
		return err
	}
	done := make(chan struct{})
	go func() { _ = cmd.Wait(); close(done) }()
	defer func() { _ = cmd.Process.Kill(); <-done }()
	ticker := time.NewTicker(200 * time.Millisecond)
	defer ticker.Stop()
	timer := time.NewTimer(60 * time.Second)
	defer timer.Stop()
	for {
		select {
		case <-ticker.C:
			if C.notify_check(token, &changed) == C.NOTIFY_STATUS_OK && changed != 0 {
				return nil
			}
		case <-done:
			if C.notify_check(token, &changed) == C.NOTIFY_STATUS_OK && changed != 0 {
				return nil
			}
			return errors.New("应用启动前已退出")
		case <-timer.C:
			return unconfirmed
		}
	}
}
