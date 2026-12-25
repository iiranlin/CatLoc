package main

import (
	"bytes"
	"encoding/binary"
	"testing"
)

func buildARPC(payload []byte) []byte {
	var out []byte
	out = append(out, 0, 2) // version 2
	for _, s := range []string{"zh_CN", "com.apple.locationd", "27.3"} {
		out = append(out, byte(len(s)>>8), byte(len(s)))
		out = append(out, []byte(s)...)
	}
	out = append(out, 0, 0, 0, 1)
	out = append(out, byte(len(payload)>>24), byte(len(payload)>>16), byte(len(payload)>>8), byte(len(payload)))
	out = append(out, payload...)
	return out
}

func buildSampleRequestModel() []byte {
	// WifiDevice: field 1 bssid, field 2 old location
	oldLoc := encodeVarintField(1, 2254457700)
	oldLoc = append(oldLoc, encodeVarintField(2, 11394114000)...)
	wifi := encodeBytesField(1, 2, []byte("aa:bb:cc:dd:ee:ff"))
	wifi = append(wifi, encodeBytesField(2, 2, oldLoc)...)
	// second wifi without location
	wifi2 := encodeBytesField(1, 2, []byte("11:22:33:44:55:66"))
	// outer model: field2 x2, field3/4 (drop), field5 app bundle (keep), field33 deviceType (drop)
	var model []byte
	model = append(model, encodeBytesField(2, 2, wifi)...)
	model = append(model, encodeBytesField(2, 2, wifi2)...)
	model = append(model, encodeVarintField(3, 1)...)
	model = append(model, encodeVarintField(4, 2)...)
	model = append(model, encodeBytesField(5, 2, []byte("com.apple.locationd"))...)
	dt := encodeBytesField(1, 2, []byte("iOS"))
	model = append(model, encodeBytesField(33, 2, dt)...)
	return model
}

func TestSyntheticResponse(t *testing.T) {
	req := buildARPC(buildSampleRequestModel())
	target := targetState{
		Enabled:            true,
		Latitude:           37.3349,
		Longitude:          -122.009,
		HorizontalAccuracy: 4,
		VerticalAccuracy:   10,
		Altitude:           480,
	}
	resp, err := buildSyntheticWLocResponse(req, target)
	if err != nil {
		t.Fatalf("buildSyntheticWLocResponse: %v", err)
	}
	if !bytes.HasPrefix(resp, syntheticResponsePrefix) {
		t.Fatalf("bad prefix: %x", resp[:8])
	}
	n := int(resp[8])<<8 | int(resp[9])
	if n != len(resp)-10 {
		t.Fatalf("declared length %d != actual %d", n, len(resp)-10)
	}
	fields, err := parseMessage(resp[10:])
	if err != nil {
		t.Fatalf("parse response model: %v", err)
	}
	wifiCount := 0
	for _, f := range fields {
		if (f.no == 3 || f.no == 4 || f.no == 33) && f.wire == 0 || f.no == 33 {
			t.Fatalf("field %d should have been dropped", f.no)
		}
		if f.no == 2 && f.wire == 2 {
			wifiCount++
			wf, err := parseMessage(f.value)
			if err != nil {
				t.Fatalf("parse wifi: %v", err)
			}
			var loc []byte
			hasBssid := false
			for _, x := range wf {
				if x.no == 1 {
					hasBssid = true
				}
				if x.no == 2 && x.wire == 2 {
					loc = x.value
				}
			}
			if !hasBssid || loc == nil {
				t.Fatalf("wifi device missing bssid or location: %+v", wf)
			}
			lf, err := parseMessage(loc)
			if err != nil {
				t.Fatalf("parse location: %v", err)
			}
			var lat, lon int64 = 0, 0
			for _, x := range lf {
				if x.no == 1 && x.wire == 0 {
					lat = int64(x.varint)
				}
				if x.no == 2 && x.wire == 0 {
					lon = int64(x.varint)
				}
			}
			if lat != 3733490000 {
				t.Fatalf("lat = %d", lat)
			}
			// -122.009 * 1e8 = -12200900000, encoded as two's complement varint
			if lon != -12200900000 {
				t.Fatalf("lon = %d", lon)
			}
		}
	}
	if wifiCount != 2 {
		t.Fatalf("wifiCount = %d, want 2", wifiCount)
	}
}

func TestParseARPCPayloadPayloadLength(t *testing.T) {
	req := buildARPC([]byte{1, 2, 3, 4})
	p, err := parseARPCPayload(req)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(p, []byte{1, 2, 3, 4}) {
		t.Fatalf("payload = %x", p)
	}
	if _, err := parseARPCPayload([]byte{0, 2, 0, 0}); err == nil {
		t.Fatal("expected truncated ARPC error")
	}
	_ = binary.BigEndian
}
