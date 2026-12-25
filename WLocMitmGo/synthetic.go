package main

import (
	"encoding/binary"
	"errors"
	"fmt"
	"math"
)

// Parse the ARPC envelope, rewrite every WiFi device's location to the target,
// drop numCellResults/numWifiResults/deviceType, and wrap the response.

var syntheticResponsePrefix = []byte{0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00}

func parseARPCPayload(data []byte) ([]byte, error) {
	if len(data) < 2 {
		return nil, errors.New("ARPC truncated (version)")
	}
	off := 2 // version uint16 BE
	for i := 0; i < 3; i++ {
		if off+2 > len(data) {
			return nil, errors.New("ARPC truncated (string length)")
		}
		n := int(binary.BigEndian.Uint16(data[off:]))
		off += 2
		if n < 0 || off+n > len(data) {
			return nil, errors.New("ARPC truncated (string)")
		}
		off += n
	}
	if off+8 > len(data) {
		return nil, errors.New("ARPC truncated (function/payload length)")
	}
	off += 4 // functionID
	payloadLen := int(binary.BigEndian.Uint32(data[off:]))
	off += 4
	if payloadLen < 0 || off+payloadLen > len(data) {
		return nil, fmt.Errorf("ARPC invalid payload length %d (remaining %d)", payloadLen, len(data)-off)
	}
	return data[off : off+payloadLen], nil
}

// buildLocationMessage builds the WLOC location message:
// fields 1..6, 11, 12 with the configured target and fixed flags.
func buildLocationMessage(t targetState) []byte {
	var b []byte
	b = append(b, encodeVarintField(1, int64(math.Round(t.Latitude*1e8)))...)
	b = append(b, encodeVarintField(2, int64(math.Round(t.Longitude*1e8)))...)
	b = append(b, encodeVarintField(3, int64(math.Round(t.HorizontalAccuracy)))...)
	b = append(b, encodeVarintField(4, 3)...)
	b = append(b, encodeVarintField(5, int64(math.Round(t.Altitude)))...)
	b = append(b, encodeVarintField(6, int64(math.Round(t.VerticalAccuracy)))...)
	b = append(b, encodeVarintField(11, 63)...)
	b = append(b, encodeVarintField(12, 467)...)
	return b
}

// patchWifiDevice rebuilds a WifiDevice message with field 2 (location) replaced.
func patchWifiDevice(raw []byte, loc []byte) ([]byte, error) {
	fields, err := parseMessage(raw)
	if err != nil {
		return nil, err
	}
	var out []byte
	replaced := false
	for _, f := range fields {
		if f.no == 2 && f.wire == 2 {
			if replaced {
				continue
			}
			out = append(out, encodeBytesField(2, 2, loc)...)
			replaced = true
			continue
		}
		out = append(out, f.raw...)
	}
	if !replaced {
		out = append(out, encodeBytesField(2, 2, loc)...)
	}
	return out, nil
}

// patchWLocModelSynthetic rewrites the WLoc model:
// - every field 2 (wifi device) gets location replaced
// - fields 3 (numCellResults), 4 (numWifiResults), 33 (deviceType) are dropped
// - all other fields (5 appBundleID, 22/25 cell tower, unknown) are preserved
func patchWLocModelSynthetic(payload []byte, t targetState) ([]byte, error) {
	fields, err := parseMessage(payload)
	if err != nil {
		return nil, err
	}
	loc := buildLocationMessage(t)
	var out []byte
	wifiCount := 0
	for _, f := range fields {
		switch {
		case f.no == 3 || f.no == 4 || f.no == 33:
			continue
		case f.no == 2 && f.wire == 2:
			device, err := patchWifiDevice(f.value, loc)
			if err != nil {
				return nil, err
			}
			wifiCount++
			out = append(out, encodeBytesField(2, 2, device)...)
		default:
			out = append(out, f.raw...)
		}
	}
	if wifiCount == 0 {
		return nil, errors.New("request payload has no WiFi devices")
	}
	infof("[wloc] synthetic payload wifiDevices=%d", wifiCount)
	return out, nil
}

func buildSyntheticWLocResponse(requestBody []byte, t targetState) ([]byte, error) {
	if len(requestBody) == 0 {
		return nil, errors.New("empty request body")
	}
	payload, err := parseARPCPayload(requestBody)
	if err != nil {
		return nil, err
	}
	patched, err := patchWLocModelSynthetic(payload, t)
	if err != nil {
		return nil, err
	}
	if len(patched) > 65535 {
		return nil, fmt.Errorf("response payload too large: %d", len(patched))
	}
	out := make([]byte, 0, len(syntheticResponsePrefix)+2+len(patched))
	out = append(out, syntheticResponsePrefix...)
	out = append(out, byte(len(patched)>>8), byte(len(patched)&0xff))
	out = append(out, patched...)
	return out, nil
}
