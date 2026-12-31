//go:build darwin && !ios

package main

/*
#cgo LDFLAGS: -framework SystemConfiguration -framework Foundation
#include <stdlib.h>
int nodex_proxy_begin(int restore, const char *keys, const void **session, char **current);
int nodex_proxy_apply(const void *session, const char *patches);
void nodex_proxy_end(const void *session);
*/
import "C"

import (
	"encoding/json"
	"errors"
	"io"
	"time"
	"unsafe"
)

var systemProxy = proxySession{
	path:   "/var/db/io.github.zzgb.nodex.mactun-proxy.json",
	update: updateSystemProxy,
}

func recoverSystemProxy() error { return systemProxy.Close() }

func openSystemProxy(port uint16) (io.Closer, error) {
	if err := systemProxy.enable(port); err != nil {
		return nil, err
	}
	return systemProxy, nil
}

func updateSystemProxy(restore bool, edit func(proxyServices) (proxyServices, error)) error {
	var restoring C.int
	if restore {
		restoring = 1
	}
	// 用同一份接管定义生成读取白名单，不把系统中其他设置或秘密带进备份。
	keys := make([]string, 0, len(localProxy(0)))
	for key := range localProxy(0) {
		keys = append(keys, key)
	}
	names, err := json.Marshal(keys)
	if err != nil {
		return err
	}
	allowed := C.CString(string(names))
	defer C.free(unsafe.Pointer(allowed))
	var prefs unsafe.Pointer
	var raw *C.char
	// 避免等待系统偏好设置或其他工具长期持有的锁，确保控制套接字可及时关闭。
	for i := 0; ; i++ {
		status := C.nodex_proxy_begin(restoring, allowed, &prefs, &raw)
		if status == 0 {
			break
		}
		if status != 1 || i == 10 {
			return errors.New("无法锁定或读取 macOS 网络服务配置")
		}
		time.Sleep(100 * time.Millisecond)
	}
	defer C.nodex_proxy_end(prefs)
	defer C.free(unsafe.Pointer(raw))
	var current proxyServices
	if json.Unmarshal([]byte(C.GoString(raw)), &current) != nil {
		return errors.New("无法解析 macOS 系统代理设置")
	}
	patches, err := edit(current)
	if err != nil {
		return err
	}
	data, err := json.Marshal(patches)
	if err != nil {
		return err
	}
	changes := C.CString(string(data))
	defer C.free(unsafe.Pointer(changes))
	if C.nodex_proxy_apply(prefs, changes) != 0 {
		return errors.New("macOS 未能应用系统代理设置")
	}
	return nil
}
