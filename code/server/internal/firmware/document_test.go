package firmware

import (
	"bytes"
	"os/exec"
	"testing"
)

// TestRoundTripCanonicalFormat verifies we re-serialize firmware metadata to
// the canonical format produced by generate_firmware_json.py — i.e.
// json.dump(indent=2, ensure_ascii=False) — preserving device/variant order.
func TestRoundTripCanonicalFormat(t *testing.T) {
	raw := []byte(`{"X-9000 V3":{"Normal":{"latest":"20260630","url":"x9.bin","md5":"abc","updateInfoFile":"x9.json"},"Race":{"latest":"20260701","url":"race.bin","md5":"def"}},"极限系列":{"标准":{"latest":"20260702","url":"cn.bin","md5":"ghi"}}}`)

	doc := &Document{}
	if err := doc.UnmarshalJSON(raw); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	out, err := doc.Marshal()
	if err != nil {
		t.Fatalf("marshal: %v", err)
	}

	want := canonicalPython(t, raw)
	if string(out) != want {
		t.Errorf("output does not match Python canonical form.\n--- want (len=%d) ---\n%s\n--- got (len=%d) ---\n%s",
			len(want), want, len(out), out)
	}
}

// canonicalPython renders raw firmware.json the way generate_firmware_json.py
// would (json.dump indent=2, ensure_ascii=False), preserving key order.
func canonicalPython(t *testing.T, raw []byte) string {
	t.Helper()
	script := `import json,sys,collections
raw=sys.stdin.buffer.read().decode('utf-8')
d=json.loads(raw, object_pairs_hook=collections.OrderedDict)
sys.stdout.write(json.dumps(d, indent=2, ensure_ascii=False))`
	cmd := exec.Command("python3", "-c", script)
	cmd.Stdin = bytes.NewReader(raw)
	var out bytes.Buffer
	cmd.Stdout = &out
	if err := cmd.Run(); err != nil {
		t.Skipf("python3 unavailable for canonical comparison: %v", err)
	}
	return out.String()
}

func TestUpsertAndDelete(t *testing.T) {
	doc := &Document{}
	if err := doc.UnmarshalJSON([]byte("{\n}")); err != nil {
		// empty object edge case
		doc = &Document{}
	}
	doc.Upsert("DevA", "Normal", Entry{Latest: "20260101", URL: "a.bin", MD5: "abc"})
	doc.Upsert("DevA", "B", Entry{Latest: "20260102", URL: "b.bin", MD5: "def"})
	doc.Upsert("DevA", "Normal", Entry{Latest: "20260103", URL: "a2.bin", MD5: "ghi"})

	m := doc.ToMap()
	if m["DevA"]["Normal"].URL != "a2.bin" {
		t.Errorf("upsert update failed: %+v", m["DevA"]["Normal"])
	}
	if len(m["DevA"]) != 2 {
		t.Errorf("expected 2 variants, got %d", len(m["DevA"]))
	}

	removed := doc.Delete("DevA", "Normal")
	if removed == nil || removed.URL != "a2.bin" {
		t.Errorf("delete returned %+v", removed)
	}
	if doc.Delete("DevA", "B") == nil {
		t.Errorf("expected delete B to succeed")
	}
	if len(doc.ToMap()) != 0 {
		t.Errorf("expected empty doc after deleting all variants")
	}
}
