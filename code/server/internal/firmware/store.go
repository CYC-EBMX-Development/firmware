// Package firmware reads and writes firmware.json while preserving the
// device insertion order, and keeps firmware.md5 in sync.
//
// firmware.json shape:
//
//	device -> variant -> { latest, url, md5, updateInfoFile? }
//
// Standard map-based JSON would lose device/variant ordering and produce huge,
// noisy diffs on every publish. We therefore model the document with ordered
// containers that round-trip the on-disk layout faithfully.
package firmware

import (
	"bytes"
	"crypto/md5"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
)

const (
	jsonFile = "firmware.json"
	md5File  = "firmware.md5"
)

var ErrFileReferenced = errors.New("file is referenced by firmware metadata")

// Entry is a single firmware record for a device/variant.
type Entry struct {
	Latest         string `json:"latest"`
	URL            string `json:"url"`
	MD5            string `json:"md5"`
	UpdateInfoFile string `json:"updateInfoFile,omitempty"`
}

// Store provides serialized access to firmware.json / firmware.md5 in dir.
type Store struct {
	dir string
	mu  sync.Mutex
}

// NewStore creates a store for the given directory (the managed cyc dir).
func NewStore(dir string) *Store {
	return &Store{dir: dir}
}

func (s *Store) jsonPath() string { return filepath.Join(s.dir, jsonFile) }
func (s *Store) md5Path() string  { return filepath.Join(s.dir, md5File) }

// Read loads the current firmware document, preserving order.
func (s *Store) Read() (*Document, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.readLocked()
}

func (s *Store) readLocked() (*Document, error) {
	raw, err := os.ReadFile(s.jsonPath())
	if err != nil {
		return nil, fmt.Errorf("read %s: %w", jsonFile, err)
	}
	doc := &Document{}
	if err := json.Unmarshal(raw, doc); err != nil {
		return nil, fmt.Errorf("parse %s: %w", jsonFile, err)
	}
	return doc, nil
}

// UpsertEntry inserts or updates a device/variant entry, then persists the
// document and re-syncs firmware.md5.
func (s *Store) UpsertEntry(device, variant string, e Entry) (*Document, error) {
	s.mu.Lock()
	defer s.mu.Unlock()

	doc, err := s.readLocked()
	if err != nil {
		return nil, err
	}
	doc.Upsert(device, variant, e)
	if err := s.writeLocked(doc); err != nil {
		return nil, err
	}
	return doc, nil
}

// DeleteResult reports what a delete operation removed.
type DeleteResult struct {
	// Removed is the deleted entry (nil if the entry did not exist).
	Removed *Entry
	// DeletedFiles lists associated files (.bin / updateInfoFile) that were
	// actually removed from disk as part of the cascade.
	DeletedFiles []string
}

// DeleteEntry removes a device/variant entry, persists firmware.json,
// re-syncs firmware.md5, and cascades deletion of the entry's associated
// .bin and updateInfoFile — but only when no remaining entry still
// references those files. Returns the removed entry (if any) and the list of
// files actually deleted.
func (s *Store) DeleteEntry(device, variant string) (*Document, *DeleteResult, error) {
	s.mu.Lock()
	defer s.mu.Unlock()

	doc, err := s.readLocked()
	if err != nil {
		return nil, nil, err
	}
	removed := doc.Delete(device, variant)
	if removed == nil {
		return doc, &DeleteResult{DeletedFiles: []string{}}, nil
	}
	if err := s.writeLocked(doc); err != nil {
		return nil, nil, err
	}

	res := &DeleteResult{Removed: removed, DeletedFiles: []string{}}
	// Cascade: delete the entry's .bin and updateInfoFile, skipping any file
	// still referenced by a remaining entry.
	used := referencedFiles(doc)
	for _, name := range []string{removed.URL, removed.UpdateInfoFile} {
		if name == "" || used[name] {
			continue
		}
		deleted, err := s.deleteFileLocked(name)
		if err != nil {
			return nil, nil, err
		}
		if deleted {
			res.DeletedFiles = append(res.DeletedFiles, name)
		}
	}
	return doc, res, nil
}

// DeleteUnreferencedFirmware removes an uploaded .bin only when no firmware
// entry references it.
func (s *Store) DeleteUnreferencedFirmware(name string) (bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()

	if name != filepath.Base(name) || name == "" || name == ".." || !strings.HasSuffix(name, ".bin") {
		return false, fmt.Errorf("refusing to delete invalid firmware file %q", name)
	}
	doc, err := s.readLocked()
	if err != nil {
		return false, err
	}
	if referencedFiles(doc)[name] {
		return false, fmt.Errorf("%w: %q", ErrFileReferenced, name)
	}
	return s.deleteFileLocked(name)
}

// referencedFiles returns the set of url / updateInfoFile names still used by
// any entry in doc.
func referencedFiles(doc *Document) map[string]bool {
	used := make(map[string]bool)
	for _, fe := range doc.Entries() {
		if fe.Entry.URL != "" {
			used[fe.Entry.URL] = true
		}
		if fe.Entry.UpdateInfoFile != "" {
			used[fe.Entry.UpdateInfoFile] = true
		}
	}
	return used
}

// deleteFileLocked removes a single managed file by its (basename) name.
// It refuses anything that is not a plain basename within the managed dir, and
// never deletes the managed metadata files. A missing file is not an error.
// Returns whether a file was actually removed.
func (s *Store) deleteFileLocked(name string) (bool, error) {
	if name != filepath.Base(name) || name == "" || name == ".." {
		return false, fmt.Errorf("refusing to delete unsafe path %q", name)
	}
	if name == jsonFile || name == md5File {
		return false, fmt.Errorf("refusing to delete managed file %q", name)
	}
	full := filepath.Join(s.dir, name)
	if err := os.Remove(full); err != nil {
		if os.IsNotExist(err) {
			return false, nil
		}
		return false, fmt.Errorf("delete %s: %w", name, err)
	}
	return true, nil
}

// writeLocked atomically writes firmware.json then syncs firmware.md5.
func (s *Store) writeLocked(doc *Document) error {
	data, err := doc.Marshal()
	if err != nil {
		return fmt.Errorf("marshal firmware.json: %w", err)
	}
	if err := atomicWrite(s.jsonPath(), data); err != nil {
		return err
	}
	// firmware.md5 = md5 of the firmware.json file bytes, no trailing newline.
	sum := md5.Sum(data)
	hexsum := hex.EncodeToString(sum[:]) // lowercase hex
	if err := atomicWrite(s.md5Path(), []byte(hexsum)); err != nil {
		return err
	}
	return nil
}

// SyncMD5 recomputes firmware.md5 from the current firmware.json on disk.
// Useful as a standalone consistency action.
func (s *Store) SyncMD5() (string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()

	raw, err := os.ReadFile(s.jsonPath())
	if err != nil {
		return "", fmt.Errorf("read %s: %w", jsonFile, err)
	}
	sum := md5.Sum(raw)
	hexsum := hex.EncodeToString(sum[:])
	if err := atomicWrite(s.md5Path(), []byte(hexsum)); err != nil {
		return "", err
	}
	return hexsum, nil
}

// MD5InSync reports whether firmware.md5 matches the current firmware.json.
func (s *Store) MD5InSync() (bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()

	raw, err := os.ReadFile(s.jsonPath())
	if err != nil {
		return false, fmt.Errorf("read %s: %w", jsonFile, err)
	}
	want := md5.Sum(raw)
	wantHex := hex.EncodeToString(want[:])

	got, err := os.ReadFile(s.md5Path())
	if err != nil {
		return false, fmt.Errorf("read %s: %w", md5File, err)
	}
	return bytes.Equal(bytes.TrimSpace(got), []byte(wantHex)), nil
}

// FileMD5 computes the lowercase hex md5 of an arbitrary file in the dir.
func FileMD5(path string) (string, error) {
	raw, err := os.ReadFile(path)
	if err != nil {
		return "", err
	}
	sum := md5.Sum(raw)
	return hex.EncodeToString(sum[:]), nil
}

// atomicWrite writes data to path via a temp file + rename.
func atomicWrite(path string, data []byte) error {
	dir := filepath.Dir(path)
	tmp, err := os.CreateTemp(dir, ".tmp-*")
	if err != nil {
		return fmt.Errorf("create temp: %w", err)
	}
	tmpName := tmp.Name()
	defer os.Remove(tmpName)

	if _, err := tmp.Write(data); err != nil {
		tmp.Close()
		return fmt.Errorf("write temp: %w", err)
	}
	if err := tmp.Close(); err != nil {
		return fmt.Errorf("close temp: %w", err)
	}
	if err := os.Rename(tmpName, path); err != nil {
		return fmt.Errorf("rename temp: %w", err)
	}
	return nil
}
