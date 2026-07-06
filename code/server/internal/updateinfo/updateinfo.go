// Package updateinfo reads and writes multilingual updateInfoFile JSON files.
//
// Shape (see product spec):
//
//	{ "version": {lang:text}, "date": {lang:text},
//	  "title": {lang:text}, "content": {lang:text} }
//
// Each field is a language -> text map across 11 languages. content is a single
// string per language using "## " line prefixes for sub-headings.
package updateinfo

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

// Languages is the canonical, ordered set of supported language codes.
var Languages = []string{
	"en_US", "fr", "zh_CN", "zh_Hant", "de", "es", "ja", "ko", "it", "ru", "ar",
}

// RequiredLanguages must be present (product rule: Chinese + English baseline).
var RequiredLanguages = []string{"en_US", "zh_CN"}

// Content is one updateInfoFile document.
type Content struct {
	Version map[string]string `json:"version"`
	Date    map[string]string `json:"date"`
	Title   map[string]string `json:"title"`
	Content map[string]string `json:"content"`
}

// Store manages updateInfoFile JSON files within dir.
type Store struct {
	dir string
}

// NewStore creates a store rooted at dir (the managed test/cyc).
func NewStore(dir string) *Store {
	return &Store{dir: dir}
}

func (s *Store) path(file string) (string, error) {
	if err := validateFilename(file); err != nil {
		return "", err
	}
	return filepath.Join(s.dir, file), nil
}

// Read loads an updateInfoFile.
func (s *Store) Read(file string) (*Content, error) {
	p, err := s.path(file)
	if err != nil {
		return nil, err
	}
	raw, err := os.ReadFile(p)
	if err != nil {
		return nil, fmt.Errorf("read %s: %w", file, err)
	}
	var c Content
	if err := json.Unmarshal(raw, &c); err != nil {
		return nil, fmt.Errorf("parse %s: %w", file, err)
	}
	return &c, nil
}

// Write persists an updateInfoFile using 4-space indentation (matching the
// existing samples) and non-escaped unicode.
func (s *Store) Write(file string, c *Content) error {
	p, err := s.path(file)
	if err != nil {
		return err
	}
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	enc.SetIndent("", "    ")
	if err := enc.Encode(c); err != nil {
		return fmt.Errorf("marshal %s: %w", file, err)
	}
	data := bytes.TrimRight(buf.Bytes(), "\n")
	return atomicWrite(p, data)
}

// Exists reports whether an updateInfoFile is present.
func (s *Store) Exists(file string) bool {
	p, err := s.path(file)
	if err != nil {
		return false
	}
	_, err = os.Stat(p)
	return err == nil
}

// MissingRequiredLanguages returns required language codes absent from any
// field, useful for validation feedback.
func (c *Content) MissingRequiredLanguages() []string {
	var missing []string
	for _, lang := range RequiredLanguages {
		if blank(c.Version[lang]) || blank(c.Date[lang]) ||
			blank(c.Title[lang]) || blank(c.Content[lang]) {
			missing = append(missing, lang)
		}
	}
	return missing
}

func blank(s string) bool { return strings.TrimSpace(s) == "" }

func validateFilename(file string) error {
	if file == "" {
		return fmt.Errorf("filename required")
	}
	if file != filepath.Base(file) || strings.Contains(file, "..") {
		return fmt.Errorf("invalid filename %q", file)
	}
	if !strings.HasSuffix(file, ".json") {
		return fmt.Errorf("updateInfoFile must end with .json")
	}
	if file == "firmware.json" {
		return fmt.Errorf("filename conflicts with firmware.json")
	}
	return nil
}

func atomicWrite(path string, data []byte) error {
	dir := filepath.Dir(path)
	tmp, err := os.CreateTemp(dir, ".tmp-*")
	if err != nil {
		return err
	}
	name := tmp.Name()
	defer os.Remove(name)
	if _, err := tmp.Write(data); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	return os.Rename(name, path)
}
