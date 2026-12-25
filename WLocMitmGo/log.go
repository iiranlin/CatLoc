package main

import (
	"fmt"
	"log"
	"strings"
	"sync"
)

type logLevel int

const (
	levelOff logLevel = iota
	levelError
	levelWarn
	levelInfo
	levelDebug
)

var (
	curLogLevel   = levelInfo
	curLogLevelMu sync.RWMutex
)

func parseLogLevel(s string) logLevel {
	switch strings.ToLower(strings.TrimSpace(s)) {
	case "off", "0", "none", "silent":
		return levelOff
	case "error", "1":
		return levelError
	case "warn", "warning", "2":
		return levelWarn
	case "debug", "4":
		return levelDebug
	case "all", "5":
		return levelDebug
	case "info", "3", "":
		return levelInfo
	}
	return levelInfo
}

func setLogLevel(l logLevel) {
	curLogLevelMu.Lock()
	curLogLevel = l
	curLogLevelMu.Unlock()
}

func logAt(l logLevel, format string, args ...any) {
	curLogLevelMu.RLock()
	cur := curLogLevel
	curLogLevelMu.RUnlock()
	if cur < l || cur == levelOff {
		return
	}
	log.Print(fmt.Sprintf(format, args...))
}

func errorf(format string, args ...any) { logAt(levelError, format, args...) }
func warnf(format string, args ...any)  { logAt(levelWarn, format, args...) }
func infof(format string, args ...any)  { logAt(levelInfo, format, args...) }
func debugf(format string, args ...any) { logAt(levelDebug, format, args...) }
