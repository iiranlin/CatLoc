package main

import (
	"bytes"
	"compress/gzip"
	"crypto/x509"
	"encoding/hex"
	"math"
	"testing"
)

func buildFixture() []byte {
	loc0 := encodeVarintField(1, int64(math.Round(22.544577*1e8)))
	loc0 = append(loc0, encodeVarintField(2, int64(math.Round(113.94114*1e8)))...)
	loc0 = append(loc0, encodeVarintField(3, 25)...)
	wifi := encodeBytesField(1, 2, []byte("aa:bb:cc:dd:ee:ff"))
	wifi = append(wifi, encodeBytesField(2, 2, loc0)...)

	cellLoc := encodeVarintField(1, int64(math.Round(22.5*1e8)))
	cellLoc = append(cellLoc, encodeVarintField(2, int64(math.Round(113.9*1e8)))...)
	cellLoc = append(cellLoc, encodeVarintField(3, 50)...)
	cell := encodeVarintField(1, 12345)
	cell = append(cell, encodeBytesField(5, 2, cellLoc)...)

	var outer []byte
	outer = append(outer, encodeBytesField(2, 2, wifi)...)
	outer = append(outer, encodeVarintField(3, 7)...)
	outer = append(outer, encodeBytesField(22, 2, cell)...)
	outer = append(outer, encodeBytesField(24, 2, cell)...)

	var frame []byte
	frame = append(frame, 1, 2, 3, 4, 5, 6, 7, 8)
	frame = append(frame, byte(len(outer)>>8), byte(len(outer)))
	frame = append(frame, outer...)
	frame = append(frame, []byte("TAIL")...)
	return frame
}

// Expected output was cross-checked against the original dist/wloc.js running
// in Node.js with `longitude=-122.009&latitude=37.3349&accuracy=25&randomRadius=0`.
const expectedPatchedHex = "0102030405060708006212280a1161613a62623a63633a64643a65653a6666121308d092a2f40d10e09494c6d2ffffffff0118191807b2011808b9602a1308d092a2f40d10e09494c6d2ffffffff011819c2011808b9602a1308d092a2f40d10e09494c6d2ffffffff0118195441494c"

func TestPatchMatchesJS(t *testing.T) {
	target := coords{Longitude: -122.009, Latitude: 37.3349, Accuracy: 25}
	out, st, err := patchWlocBody(buildFixture(), target)
	if err != nil {
		t.Fatalf("patchWlocBody: %v", err)
	}
	if got := hex.EncodeToString(out); got != expectedPatchedHex {
		t.Fatalf("patched output mismatch:\ngot  %s\nwant %s", got, expectedPatchedHex)
	}
	if st.locations != 3 || st.wifi != 1 || st.cell != 2 || st.skipped != 0 {
		t.Fatalf("unexpected stats: %+v", st)
	}
}

func TestPatchGzip(t *testing.T) {
	var buf bytes.Buffer
	zw := gzip.NewWriter(&buf)
	if _, err := zw.Write(buildFixture()); err != nil {
		t.Fatal(err)
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	target := coords{Longitude: -122.009, Latitude: 37.3349, Accuracy: 25}
	out, _, err := patchWlocBody(buf.Bytes(), target)
	if err != nil {
		t.Fatalf("patchWlocBody(gzip): %v", err)
	}
	if got := hex.EncodeToString(out); got != expectedPatchedHex {
		t.Fatalf("gzip patched output mismatch:\ngot  %s\nwant %s", got, expectedPatchedHex)
	}
}

func TestAttackerLeafIsMalformed(t *testing.T) {
	bad, err := generateAttacker()
	if err != nil {
		t.Fatal(err)
	}
	if _, err := x509.ParseCertificate(bad.Certificate[0]); err == nil {
		t.Fatal("malformed leaf unexpectedly parses as X.509")
	}
}
