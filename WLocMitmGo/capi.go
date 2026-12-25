package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"log"
	"os"
	"sync"
)

// WLOC MITM TLS certificate-chain bypass based on CVE-2026-114015:
// https://github.com/acheong08/CVE-2026-114015

var cAPIMu sync.Mutex

//export wloc_mitm_start
func wloc_mitm_start(port C.int, logPath *C.char) C.int {
	cAPIMu.Lock()
	defer cAPIMu.Unlock()
	log.SetFlags(log.LstdFlags | log.Lmicroseconds)
	if logPath != nil && *logPath != 0 {
		path := C.GoString(logPath)
		if f, err := os.OpenFile(path, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644); err == nil {
			log.SetOutput(f)
			setMitmLogFile(path)
		} else if f, err := os.OpenFile(os.TempDir()+"/wloc-mitm.log", os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644); err == nil {
			log.SetOutput(f)
			setMitmLogFile(os.TempDir() + "/wloc-mitm.log")
		}
	}
	if port <= 0 || port > 65535 {
		return -1
	}
	if err := startMitm(int(port)); err != nil {
		errorf("[wloc-mitm] start failed: %v", err)
		return -1
	}
	if err := startAdmin(int(port) + 1); err != nil {
		warnf("[wloc-mitm] admin server start failed: %v", err)
	}
	infof("[wloc-mitm] started on 127.0.0.1:%d (CVE-2026-114015 malformed leaf)", port)
	return 0
}

//export wloc_mitm_stop
func wloc_mitm_stop() {
	cAPIMu.Lock()
	defer cAPIMu.Unlock()
	stopMitm()
	stopAdmin()
	infof("[wloc-mitm] stopped")
}

//export wloc_mitm_set_target
func wloc_mitm_set_target(enabled C.int, latitude C.double, longitude C.double, horizontalAccuracy C.double, verticalAccuracy C.double, altitude C.double) {
	setTarget(targetState{
		Enabled:            enabled != 0,
		Latitude:           float64(latitude),
		Longitude:          float64(longitude),
		HorizontalAccuracy: float64(horizontalAccuracy),
		VerticalAccuracy:   float64(verticalAccuracy),
		Altitude:           float64(altitude),
	})
}

func main() {}
