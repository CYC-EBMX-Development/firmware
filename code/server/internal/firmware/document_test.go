package firmware

import (
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

// TestRoundTripRealFile parses the real test/cyc/firmware.json (which is
// hand-edited with inconsistent spacing) and verifies we re-serialize it to
// the canonical format produced by generate_firmware_json.py — i.e.
// json.dump(indent=2, ensure_ascii=False) — preserving device/variant order.
func TestRoundTripRealFile(t *testing.T) {
	repoRoot := findRepoRoot(t)
	path := filepath.Join(repoRoot, "test", "cyc", "firmware.json")
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read fixture: %v", err)
	}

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

func findRepoRoot(t *testing.T) string {
	t.Helper()
	dir, err := os.Getwd()
	if err != nil {
		t.Fatalf("getwd: %v", err)
	}
	for i := 0; i < 6; i++ {
		if _, err := os.Stat(filepath.Join(dir, ".git")); err == nil {
			return dir
		}
		dir = filepath.Dir(dir)
	}
	t.Fatalf("repo root not found")
	return ""
}
