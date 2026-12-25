package main

import (
	"bytes"
	"compress/gzip"
	"errors"
	"fmt"
	"io"
	"math"
	"regexp"
	"strings"
)

// Port of dist/wloc.js's protobuf patching pipeline:
//   frame -> outer message -> field 2 (wifi) / field 22+24 (cell) ->
//   field 2 inner location -> fields 1 (lat), 2 (lon), 3 (accuracy).

type pbField struct {
	no     int
	wire   int
	varint uint64
	value  []byte
	raw    []byte
}

type wlocStats struct {
	wifi      int
	cell      int
	locations int
	skipped   int
}

var wifiMACRe = regexp.MustCompile(`^[0-9a-fA-F]{1,2}(:[0-9a-fA-F]{1,2}){5}$`)

func readVarint(b []byte, off int) (uint64, int, error) {
	var v uint64
	var shift uint
	for {
		if off >= len(b) {
			return 0, off, errors.New("truncated varint")
		}
		c := b[off]
		off++
		if shift < 64 {
			v |= uint64(c&0x7f) << shift
		}
		if c < 0x80 {
			return v, off, nil
		}
		shift += 7
		if shift >= 70 {
			return 0, off, fmt.Errorf("varint too long at %d", off)
		}
	}
}

func encodeVarint(v uint64) []byte {
	var out [10]byte
	i := 0
	for v >= 0x80 {
		out[i] = byte(v) | 0x80
		v >>= 7
		i++
	}
	out[i] = byte(v)
	return out[:i+1]
}

func parseMessage(b []byte) ([]pbField, error) {
	fields := make([]pbField, 0, 8)
	off := 0
	for off < len(b) {
		start := off
		key, n, err := readVarint(b, off)
		if err != nil {
			return nil, err
		}
		off = n
		no := int(key >> 3)
		wire := int(key & 7)
		if no == 0 {
			return nil, fmt.Errorf("invalid protobuf field 0 at %d", start)
		}
		f := pbField{no: no, wire: wire}
		switch wire {
		case 0:
			v, n, err := readVarint(b, off)
			if err != nil {
				return nil, err
			}
			off = n
			f.varint = v
		case 1:
			end := off + 8
			if end > len(b) {
				f.value = b[off:]
				off = len(b)
			} else {
				f.value = b[off:end]
				off = end
			}
		case 2:
			l, n, err := readVarint(b, off)
			if err != nil {
				return nil, err
			}
			off = n
			if l > uint64(len(b)-off) {
				f.value = b[off:]
				off = len(b)
			} else {
				f.value = b[off : off+int(l)]
				off += int(l)
			}
		case 5:
			end := off + 4
			if end > len(b) {
				f.value = b[off:]
				off = len(b)
			} else {
				f.value = b[off:end]
				off = end
			}
		default:
			return nil, fmt.Errorf("unsupported wire type %d", wire)
		}
		f.raw = b[start:off]
		fields = append(fields, f)
	}
	return fields, nil
}

func encodeVarintField(no int, v int64) []byte {
	out := encodeVarint(uint64(no) << 3)
	return append(out, encodeVarint(uint64(v))...)
}

func encodeBytesField(no, wire int, value []byte) []byte {
	out := encodeVarint(uint64(no)<<3 | uint64(wire))
	if wire == 2 {
		out = append(out, encodeVarint(uint64(len(value)))...)
	}
	return append(out, value...)
}

func jsRound(x float64) float64 {
	return math.Floor(x + 0.5)
}

// patchLocation mirrors Ne(): fields 1/2 are latitude/longitude scaled by 1e8,
// field 3 is accuracy. If 1 and 2 are both varints, rewrite them.
func patchLocation(b []byte, t coords, st *wlocStats) ([]byte, error) {
	fields, err := parseMessage(b)
	if err != nil {
		return nil, err
	}
	hasLat, hasLon := false, false
	for _, f := range fields {
		if f.no == 1 && f.wire == 0 {
			hasLat = true
		}
		if f.no == 2 && f.wire == 0 {
			hasLon = true
		}
	}
	if !hasLat || !hasLon {
		return b, nil
	}
	var out []byte
	for _, f := range fields {
		switch {
		case f.no == 1 && f.wire == 0:
			out = append(out, encodeVarintField(1, int64(jsRound(1e8*t.Latitude)))...)
		case f.no == 2 && f.wire == 0:
			out = append(out, encodeVarintField(2, int64(jsRound(1e8*t.Longitude)))...)
		case f.no == 3 && f.wire == 0:
			out = append(out, encodeVarintField(3, int64(t.Accuracy))...)
		default:
			out = append(out, f.raw...)
		}
	}
	st.locations++
	return out, nil
}

// patchWifi mirrors Me(): field 1 must look like a MAC address; field 2 holds
// the inner location message.
func patchWifi(b []byte, t coords, st *wlocStats) ([]byte, error) {
	fields, err := parseMessage(b)
	if err != nil {
		return nil, err
	}
	isWifi := false
	for _, f := range fields {
		if f.no == 1 && f.wire == 2 && wifiMACRe.MatchString(string(f.value)) {
			isWifi = true
		}
	}
	if !isWifi {
		return b, nil
	}
	changed := false
	var out []byte
	for _, f := range fields {
		if f.no == 2 && f.wire == 2 {
			patched, err := patchLocation(f.value, t, st)
			if err != nil {
				st.skipped++
				out = append(out, f.raw...)
				continue
			}
			if !bytes.Equal(patched, f.value) {
				changed = true
			}
			out = append(out, encodeBytesField(2, 2, patched)...)
		} else {
			out = append(out, f.raw...)
		}
	}
	if changed {
		st.wifi++
	}
	return out, nil
}

// patchCell mirrors Oe(): field 5 holds the inner location message.
func patchCell(b []byte, t coords, st *wlocStats) ([]byte, error) {
	fields, err := parseMessage(b)
	if err != nil {
		return nil, err
	}
	changed := false
	var out []byte
	for _, f := range fields {
		if f.no == 5 && f.wire == 2 {
			patched, err := patchLocation(f.value, t, st)
			if err != nil {
				st.skipped++
				out = append(out, f.raw...)
				continue
			}
			if !bytes.Equal(patched, f.value) {
				changed = true
			}
			out = append(out, encodeBytesField(5, 2, patched)...)
		} else {
			out = append(out, f.raw...)
		}
	}
	if changed {
		st.cell++
	}
	return out, nil
}

// patchWlocMessage mirrors je().
func patchWlocMessage(b []byte, t coords, st *wlocStats) ([]byte, error) {
	fields, err := parseMessage(b)
	if err != nil {
		return nil, err
	}
	var out []byte
	for _, f := range fields {
		switch {
		case f.wire == 2 && f.no == 2:
			patched, err := patchWifi(f.value, t, st)
			if err != nil {
				return nil, err
			}
			out = append(out, encodeBytesField(f.no, f.wire, patched)...)
		case f.wire == 2 && (f.no == 22 || f.no == 24):
			patched, err := patchCell(f.value, t, st)
			if err != nil {
				return nil, err
			}
			out = append(out, encodeBytesField(f.no, f.wire, patched)...)
		default:
			out = append(out, f.raw...)
		}
	}
	return out, nil
}

// patchFrame mirrors Be(): 8-byte header + 2-byte big-endian length + payload + suffix.
func patchFrame(e []byte, base int, t coords, st *wlocStats) ([]byte, error) {
	if len(e) < base+10 {
		return nil, fmt.Errorf("body too short: %d, base=%d", len(e), base)
	}
	n := int(e[base+8])<<8 | int(e[base+9])
	if n <= 0 {
		return nil, fmt.Errorf("invalid empty frame length at %d", base)
	}
	if n+base+10 > len(e) {
		return nil, fmt.Errorf("invalid frame length %d at %d for %d", n, base, len(e))
	}
	header := e[base : base+8]
	payload := e[base+10 : base+10+n]
	suffix := e[base+10+n:]
	snap := *st
	patched, err := patchWlocMessage(payload, t, st)
	if err != nil {
		*st = snap
		return nil, err
	}
	d := (st.locations - snap.locations) + (st.wifi - snap.wifi) + (st.cell - snap.cell)
	if len(patched) > 65535 {
		*st = snap
		return nil, fmt.Errorf("patched payload too large: %d", len(patched))
	}
	if d <= 0 || bytes.Equal(payload, patched) {
		*st = snap
		return nil, fmt.Errorf("frame parsed but no patchable wloc payload at %d", base)
	}
	out := make([]byte, 0, len(e)+len(patched)-len(payload))
	out = append(out, header...)
	out = append(out, byte(len(patched)>>8), byte(len(patched)))
	out = append(out, patched...)
	out = append(out, suffix...)
	return out, nil
}

// patchPayload mirrors Ce().
func patchPayload(e []byte, t coords) ([]byte, wlocStats, error) {
	st := wlocStats{}
	if len(e) < 10 {
		return nil, st, fmt.Errorf("body too short: %d", len(e))
	}
	offsets := []int{0, 2, 4, 6, 8, 10, 12, 14, 16}
	seen := make(map[int]bool, len(offsets))
	for _, o := range offsets {
		seen[o] = true
	}
	maxOff := len(e) - 10
	if maxOff > 96 {
		maxOff = 96
	}
	if maxOff < 0 {
		maxOff = 0
	}
	for o := 0; o <= maxOff; o++ {
		if !seen[o] {
			seen[o] = true
			offsets = append(offsets, o)
		}
	}
	var errs []string
	for _, o := range offsets {
		snap := st
		data, err := patchFrame(e, o, t, &st)
		if err == nil {
			return data, st, nil
		}
		st = snap
		if len(errs) < 6 {
			errs = append(errs, fmt.Sprintf("@%d:%v", o, err))
		}
	}
	// Raw protobuf scan fallback, mirroring the JS fallback.
	limit := len(e)
	if limit > 256 {
		limit = 256
	}
	var rawErrs []string
	for i := 0; i <= limit; i++ {
		snap := st
		r := e[i:]
		patched, err := patchWlocMessage(r, t, &st)
		if err == nil {
			d := (st.locations - snap.locations) + (st.wifi - snap.wifi) + (st.cell - snap.cell)
			if d > 0 && !bytes.Equal(r, patched) {
				out := make([]byte, 0, i+len(patched))
				out = append(out, e[:i]...)
				out = append(out, patched...)
				return out, st, nil
			}
		}
		st = snap
		if len(rawErrs) < 6 {
			rawErrs = append(rawErrs, fmt.Sprintf("raw@%d:%v", i, err))
		}
	}
	return nil, st, fmt.Errorf("no patchable wloc payload found; %s | %s",
		strings.Join(errs, " | "), strings.Join(rawErrs, " | "))
}

func applyRandomRadius(t coords) coords {
	if !(t.RandomRadius > 0) {
		return t
	}
	dist := math.Sqrt(randFloat()) * t.RandomRadius
	bearing := 2 * math.Pi * randFloat()
	n := dist / 6378137
	latRad := t.Latitude * math.Pi / 180
	lonRad := t.Longitude * math.Pi / 180
	newLat := math.Asin(math.Sin(latRad)*math.Cos(n) + math.Cos(latRad)*math.Sin(n)*math.Cos(bearing))
	newLon := lonRad + math.Atan2(math.Sin(bearing)*math.Sin(n)*math.Cos(latRad), math.Cos(n)-math.Sin(latRad)*math.Sin(newLat))
	newLon = math.Mod(newLon+3*math.Pi, 2*math.Pi) - math.Pi
	t.Latitude = math.Round((180*newLat/math.Pi)*1e8) / 1e8
	t.Longitude = math.Round((180*newLon/math.Pi)*1e8) / 1e8
	t.RandomDistance = dist
	return t
}

// patchWlocBody mirrors Pe(): optional gzip decode, random radius, patch, re-encode.
func patchWlocBody(body []byte, target coords) ([]byte, wlocStats, error) {
	var st wlocStats
	if len(body) == 0 {
		return nil, st, errors.New("empty body")
	}
	raw := body
	wasGzip := len(raw) >= 2 && raw[0] == 0x1f && raw[1] == 0x8b
	if wasGzip {
		zr, err := gzip.NewReader(bytes.NewReader(raw))
		if err != nil {
			return nil, st, err
		}
		decoded, err := io.ReadAll(zr)
		zr.Close()
		if err != nil {
			return nil, st, err
		}
		raw = decoded
	}
	pt := applyRandomRadius(target)
	patched, st, err := patchPayload(raw, pt)
	if err != nil {
		return nil, st, err
	}
	return patched, st, nil
}
