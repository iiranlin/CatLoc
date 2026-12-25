package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"strings"
	"sync"
	"time"
)

var (
	logPathMu   sync.RWMutex
	mitmLogFile string

	adminMu     sync.Mutex
	adminServer *http.Server
	adminLn     net.Listener
)

func setMitmLogFile(path string) {
	logPathMu.Lock()
	mitmLogFile = path
	logPathMu.Unlock()
}

func getMitmLogFile() string {
	logPathMu.RLock()
	p := mitmLogFile
	logPathMu.RUnlock()
	return p
}

func tailLog(path string, maxBytes int64) ([]byte, error) {
	stat, err := os.Stat(path)
	if err != nil {
		return nil, err
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	if stat.Size() <= maxBytes {
		return io.ReadAll(f)
	}
	if _, err := f.Seek(-maxBytes, io.SeekEnd); err != nil {
		return nil, err
	}
	data, err := io.ReadAll(f)
	if err != nil {
		return nil, err
	}
	// Drop the potentially partial first line so the tail is valid UTF-8.
	if idx := strings.IndexByte(string(data), '\n'); idx >= 0 && idx+1 < len(data) {
		data = data[idx+1:]
	}
	return data, nil
}

func startAdmin(port int) error {
	if port <= 0 || port > 65535 {
		return errors.New("invalid admin port")
	}
	adminMu.Lock()
	defer adminMu.Unlock()
	if adminLn != nil {
		return nil
	}
	ln, err := net.Listen("tcp4", fmt.Sprintf("127.0.0.1:%d", port))
	if err != nil {
		return err
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/ping", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/plain; charset=utf-8")
		_, _ = io.WriteString(w, "ok")
	})
	mux.HandleFunc("/log", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/plain; charset=utf-8")
		w.Header().Set("Cache-Control", "no-store")
		path := getMitmLogFile()
		if path == "" {
			_, _ = io.WriteString(w, "未设置日志文件路径")
			return
		}
		data, err := tailLog(path, 128*1024)
		if err != nil {
			if os.IsNotExist(err) {
				_, _ = io.WriteString(w, "暂无 WLOC 日志。请先选点开始模拟，并打开地图触发定位。")
				return
			}
			_, _ = io.WriteString(w, "读取 WLOC 日志失败："+err.Error())
			return
		}
		if len(data) == 0 {
			_, _ = io.WriteString(w, "日志文件为空。请先打开地图触发定位。")
			return
		}
		_, _ = w.Write(data)
	})
	mux.HandleFunc("/log/clear", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/plain; charset=utf-8")
		path := getMitmLogFile()
		if path != "" {
			if err := os.Truncate(path, 0); err != nil && !os.IsNotExist(err) {
				_, _ = io.WriteString(w, "清空失败："+err.Error())
				return
			}
		}
		_, _ = io.WriteString(w, "ok")
	})
	mux.HandleFunc("/target", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/plain; charset=utf-8")
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		var t WlocMitmTargetJSON
		if err := json.NewDecoder(io.LimitReader(r.Body, 4096)).Decode(&t); err != nil {
			http.Error(w, "bad target json: "+err.Error(), http.StatusBadRequest)
			return
		}
		setTarget(targetState{
			Enabled:            true,
			Latitude:           t.Latitude,
			Longitude:          t.Longitude,
			HorizontalAccuracy: t.HorizontalAccuracy,
			VerticalAccuracy:   t.VerticalAccuracy,
			Altitude:           t.Altitude,
		})
		_, _ = io.WriteString(w, "ok")
	})
	adminServer = &http.Server{Handler: mux, ReadHeaderTimeout: 5 * time.Second}
	adminLn = ln
	go func() {
		_ = adminServer.Serve(ln)
	}()
	return nil
}

func stopAdmin() {
	adminMu.Lock()
	srv := adminServer
	ln := adminLn
	adminServer = nil
	adminLn = nil
	adminMu.Unlock()
	if srv != nil {
		_ = srv.Close()
	} else if ln != nil {
		_ = ln.Close()
	}
}

// WlocMitmTargetJSON matches the Swift WlocMitmTarget Codable shape.
type WlocMitmTargetJSON struct {
	Latitude           float64 `json:"latitude"`
	Longitude          float64 `json:"longitude"`
	HorizontalAccuracy float64 `json:"horizontalAccuracy"`
	VerticalAccuracy   float64 `json:"verticalAccuracy"`
	Altitude           float64 `json:"altitude"`
}
