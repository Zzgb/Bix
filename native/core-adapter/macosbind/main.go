// Personal pure-native build bridge: exports only the two calls needed by the desktop host.
package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"unsafe"

	core "nodex/core-adapter"
)

func main() {}

//export NodexPersonalInit
func NodexPersonalInit(directory *C.char) *C.char {
	return C.CString(core.Init(C.GoString(directory)))
}

//export NodexPersonalInvoke
func NodexPersonalInvoke(method, payload *C.char) *C.char {
	return C.CString(core.Invoke(C.GoString(method), C.GoString(payload)))
}

//export NodexPersonalSetStorageKey
func NodexPersonalSetStorageKey(key *C.char) {
	core.SetCoreStorageKey(C.GoString(key))
}

//export NodexPersonalFree
func NodexPersonalFree(value *C.char) {
	C.free(unsafe.Pointer(value))
}
