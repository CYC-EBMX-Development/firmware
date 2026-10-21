package firmware

import (
	"errors"
	"os"
	"path/filepath"
	"testing"
)

// newTempStore creates a Store backed by a temp dir seeded with an empty
// firmware document and the listed extra files.
func newTempStore(t *testing.T, files map[string]string) *Store {
	t.Helper()
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, jsonFile), []byte("{}\n"), 0o644); err != nil {
		t.Fatalf("seed firmware.json: %v", err)
	}
	for name, content := range files {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(content), 0o644); err != nil {
			t.Fatalf("seed %s: %v", name, err)
		}
	}
	return NewStore(dir)
}

func fileExists(dir, name string) bool {
	_, err := os.Stat(filepath.Join(dir, name))
	return err == nil
}

// TestDeleteEntryCascade verifies a deleted entry's .bin and updateInfoFile are
// removed from disk.
func TestDeleteEntryCascade(t *testing.T) {
	s := newTempStore(t, map[string]string{
		"X9000V3-20260630.bin": "binary",
		"X9000V3.json":         "{}",
	})
	if _, err := s.UpsertEntry("X9000V3", "Normal", Entry{
		Latest:         "20260630",
		URL:            "X9000V3-20260630.bin",
		MD5:            "445004340558eb8b81a12daf7d12b1c8",
		UpdateInfoFile: "X9000V3.json",
	}); err != nil {
		t.Fatalf("upsert: %v", err)
	}

	_, res, err := s.DeleteEntry("X9000V3", "Normal")
	if err != nil {
		t.Fatalf("delete: %v", err)
	}
	if res.Removed == nil {
		t.Fatal("expected removed entry, got nil")
	}
	if len(res.DeletedFiles) != 2 {
		t.Fatalf("expected 2 deleted files, got %v", res.DeletedFiles)
	}
	if fileExists(s.dir, "X9000V3-20260630.bin") {
		t.Error(".bin should have been deleted")
	}
	if fileExists(s.dir, "X9000V3.json") {
		t.Error("updateInfoFile should have been deleted")
	}
}

// TestDeleteEntryKeepsSharedFiles verifies files still referenced by another
// entry are NOT deleted.
func TestDeleteEntryKeepsSharedFiles(t *testing.T) {
	s := newTempStore(t, map[string]string{
		"shared.bin":  "binary",
		"shared.json": "{}",
	})
	shared := Entry{
		Latest:         "20260630",
		URL:            "shared.bin",
		MD5:            "445004340558eb8b81a12daf7d12b1c8",
		UpdateInfoFile: "shared.json",
	}
	if _, err := s.UpsertEntry("DEV", "Normal", shared); err != nil {
		t.Fatalf("upsert Normal: %v", err)
	}
	if _, err := s.UpsertEntry("DEV", "Pro", shared); err != nil {
		t.Fatalf("upsert Pro: %v", err)
	}

	_, res, err := s.DeleteEntry("DEV", "Normal")
	if err != nil {
		t.Fatalf("delete: %v", err)
	}
	if len(res.DeletedFiles) != 0 {
		t.Fatalf("expected no files deleted (still referenced), got %v", res.DeletedFiles)
	}
	if res.DeletedFiles == nil {
		t.Fatal("expected DeletedFiles to be an empty slice, got nil")
	}
	if !fileExists(s.dir, "shared.bin") {
		t.Error("shared.bin must be kept while Pro still references it")
	}
	if !fileExists(s.dir, "shared.json") {
		t.Error("shared.json must be kept while Pro still references it")
	}

	// Deleting the last referencing entry now removes the shared files.
	_, res, err = s.DeleteEntry("DEV", "Pro")
	if err != nil {
		t.Fatalf("delete Pro: %v", err)
	}
	if len(res.DeletedFiles) != 2 {
		t.Fatalf("expected 2 deleted files after last ref removed, got %v", res.DeletedFiles)
	}
	if fileExists(s.dir, "shared.bin") || fileExists(s.dir, "shared.json") {
		t.Error("shared files should be removed after last reference deleted")
	}
}

// TestDeleteEntryMissingFilesOK verifies a missing .bin/updateInfoFile does not
// cause an error and reports nothing deleted.
func TestDeleteEntryMissingFilesOK(t *testing.T) {
	s := newTempStore(t, nil)
	if _, err := s.UpsertEntry("DEV", "Normal", Entry{
		Latest:         "1",
		URL:            "ghost.bin",
		MD5:            "445004340558eb8b81a12daf7d12b1c8",
		UpdateInfoFile: "ghost.json",
	}); err != nil {
		t.Fatalf("upsert: %v", err)
	}
	_, res, err := s.DeleteEntry("DEV", "Normal")
	if err != nil {
		t.Fatalf("delete: %v", err)
	}
	if len(res.DeletedFiles) != 0 {
		t.Fatalf("expected no files deleted (none existed), got %v", res.DeletedFiles)
	}
	if res.DeletedFiles == nil {
		t.Fatal("expected DeletedFiles to be an empty slice, got nil")
	}
}

// TestDeleteEntryNotFound verifies deleting a missing entry returns nil Removed.
func TestDeleteEntryNotFound(t *testing.T) {
	s := newTempStore(t, nil)
	_, res, err := s.DeleteEntry("NOPE", "Normal")
	if err != nil {
		t.Fatalf("delete: %v", err)
	}
	if res.Removed != nil {
		t.Fatalf("expected nil Removed for missing entry, got %+v", res.Removed)
	}
	if res.DeletedFiles == nil {
		t.Fatal("expected DeletedFiles to be an empty slice, got nil")
	}
}

func TestDeleteUnreferencedFirmware(t *testing.T) {
	s := newTempStore(t, map[string]string{"pending.bin": "binary"})

	deleted, err := s.DeleteUnreferencedFirmware("pending.bin")
	if err != nil {
		t.Fatalf("delete uploaded firmware: %v", err)
	}
	if !deleted {
		t.Fatal("expected uploaded firmware to be deleted")
	}
	if fileExists(s.dir, "pending.bin") {
		t.Fatal("pending.bin should have been deleted")
	}
}

func TestDeleteUnreferencedFirmwareRejectsReferencedFile(t *testing.T) {
	s := newTempStore(t, map[string]string{"released.bin": "binary"})
	if _, err := s.UpsertEntry("DEV", "Normal", Entry{
		Latest: "20260630",
		URL:    "released.bin",
		MD5:    "445004340558eb8b81a12daf7d12b1c8",
	}); err != nil {
		t.Fatalf("upsert: %v", err)
	}

	deleted, err := s.DeleteUnreferencedFirmware("released.bin")
	if !errors.Is(err, ErrFileReferenced) {
		t.Fatalf("expected ErrFileReferenced, got %v", err)
	}
	if deleted {
		t.Fatal("referenced firmware must not be deleted")
	}
	if !fileExists(s.dir, "released.bin") {
		t.Fatal("released.bin must be kept")
	}
}

func TestDeleteUnreferencedFirmwareRejectsUnsafeNames(t *testing.T) {
	s := newTempStore(t, nil)
	for _, name := range []string{"../outside.bin", "firmware.json", "note.json", ""} {
		if _, err := s.DeleteUnreferencedFirmware(name); err == nil {
			t.Fatalf("expected %q to be rejected", name)
		}
	}
}
