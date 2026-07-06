package firmware

import (
	"bytes"
	"encoding/json"
	"fmt"
)

// Document models firmware.json while preserving device and variant order.
//
// On disk the file is an object of objects:
//
//	{ "<device>": { "<variant>": {entry}, ... }, ... }
//
// We decode into ordered slices so re-serialization keeps the original layout
// and yields minimal diffs.
type Document struct {
	devices []deviceNode
}

type deviceNode struct {
	name     string
	variants []variantNode
}

type variantNode struct {
	name  string
	entry Entry
}

// UnmarshalJSON decodes the ordered object structure.
func (d *Document) UnmarshalJSON(data []byte) error {
	dec := json.NewDecoder(bytes.NewReader(data))
	if err := expectDelim(dec, '{'); err != nil {
		return err
	}
	d.devices = d.devices[:0]
	for dec.More() {
		device, err := readKey(dec)
		if err != nil {
			return err
		}
		variants, err := decodeVariants(dec)
		if err != nil {
			return fmt.Errorf("device %q: %w", device, err)
		}
		d.devices = append(d.devices, deviceNode{name: device, variants: variants})
	}
	return expectDelim(dec, '}')
}

func decodeVariants(dec *json.Decoder) ([]variantNode, error) {
	if err := expectDelim(dec, '{'); err != nil {
		return nil, err
	}
	var out []variantNode
	for dec.More() {
		variant, err := readKey(dec)
		if err != nil {
			return nil, err
		}
		var e Entry
		if err := dec.Decode(&e); err != nil {
			return nil, fmt.Errorf("variant %q: %w", variant, err)
		}
		out = append(out, variantNode{name: variant, entry: e})
	}
	if err := expectDelim(dec, '}'); err != nil {
		return nil, err
	}
	return out, nil
}

func expectDelim(dec *json.Decoder, want rune) error {
	tok, err := dec.Token()
	if err != nil {
		return err
	}
	delim, ok := tok.(json.Delim)
	if !ok || rune(delim) != want {
		return fmt.Errorf("expected %q, got %v", want, tok)
	}
	return nil
}

func readKey(dec *json.Decoder) (string, error) {
	tok, err := dec.Token()
	if err != nil {
		return "", err
	}
	key, ok := tok.(string)
	if !ok {
		return "", fmt.Errorf("expected object key, got %v", tok)
	}
	return key, nil
}

// Marshal serializes the document to the on-disk format: 2-space indented,
// non-escaped unicode (matching the Python generator's ensure_ascii=False).
func (d *Document) Marshal() ([]byte, error) {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)

	buf.WriteString("{\n")
	for di, dev := range d.devices {
		writeIndent(&buf, 1)
		writeJSONString(&buf, dev.name)
		buf.WriteString(": {\n")
		for vi, v := range dev.variants {
			writeIndent(&buf, 2)
			writeJSONString(&buf, v.name)
			buf.WriteString(": ")
			entryBytes, err := marshalEntryIndented(v.entry, 2)
			if err != nil {
				return nil, err
			}
			buf.Write(entryBytes)
			if vi < len(dev.variants)-1 {
				buf.WriteString(",")
			}
			buf.WriteString("\n")
		}
		writeIndent(&buf, 1)
		buf.WriteString("}")
		if di < len(d.devices)-1 {
			buf.WriteString(",")
		}
		buf.WriteString("\n")
	}
	buf.WriteString("}")
	return buf.Bytes(), nil
}

func marshalEntryIndented(e Entry, depth int) ([]byte, error) {
	raw, err := json.Marshal(e)
	if err != nil {
		return nil, err
	}
	var buf bytes.Buffer
	if err := indentJSON(&buf, raw, depth); err != nil {
		return nil, err
	}
	return buf.Bytes(), nil
}

// indentJSON re-indents a compact JSON object to 2-space indentation nested at
// the given depth, matching Python json.dump(indent=2) output.
func indentJSON(buf *bytes.Buffer, raw []byte, depth int) error {
	prefix := indentStr(depth)
	var tmp bytes.Buffer
	if err := jsonIndent(&tmp, raw, prefix); err != nil {
		return err
	}
	buf.Write(tmp.Bytes())
	return nil
}

func jsonIndent(dst *bytes.Buffer, src []byte, prefix string) error {
	return json.Indent(dst, src, prefix, "  ")
}

func writeIndent(buf *bytes.Buffer, depth int) {
	buf.WriteString(indentStr(depth))
}

func indentStr(depth int) string {
	const unit = "  "
	s := ""
	for i := 0; i < depth; i++ {
		s += unit
	}
	return s
}

func writeJSONString(buf *bytes.Buffer, s string) {
	enc := json.NewEncoder(buf)
	enc.SetEscapeHTML(false)
	// Encoder appends a newline; trim it.
	var tmp bytes.Buffer
	e2 := json.NewEncoder(&tmp)
	e2.SetEscapeHTML(false)
	_ = e2.Encode(s)
	buf.Write(bytes.TrimRight(tmp.Bytes(), "\n"))
}

// Upsert inserts or updates an entry, preserving existing order; new devices
// and variants are appended.
func (d *Document) Upsert(device, variant string, e Entry) {
	for di := range d.devices {
		if d.devices[di].name == device {
			for vi := range d.devices[di].variants {
				if d.devices[di].variants[vi].name == variant {
					d.devices[di].variants[vi].entry = e
					return
				}
			}
			d.devices[di].variants = append(d.devices[di].variants, variantNode{name: variant, entry: e})
			return
		}
	}
	d.devices = append(d.devices, deviceNode{
		name:     device,
		variants: []variantNode{{name: variant, entry: e}},
	})
}

// Delete removes a variant (and its device if it becomes empty), returning the
// removed entry or nil if not found.
func (d *Document) Delete(device, variant string) *Entry {
	for di := range d.devices {
		if d.devices[di].name != device {
			continue
		}
		for vi := range d.devices[di].variants {
			if d.devices[di].variants[vi].name == variant {
				removed := d.devices[di].variants[vi].entry
				d.devices[di].variants = append(d.devices[di].variants[:vi], d.devices[di].variants[vi+1:]...)
				if len(d.devices[di].variants) == 0 {
					d.devices = append(d.devices[:di], d.devices[di+1:]...)
				}
				return &removed
			}
		}
	}
	return nil
}

// ToMap renders the document as a nested map for JSON API responses, where
// device/variant ordering is not required by clients.
func (d *Document) ToMap() map[string]map[string]Entry {
	out := make(map[string]map[string]Entry, len(d.devices))
	for _, dev := range d.devices {
		vm := make(map[string]Entry, len(dev.variants))
		for _, v := range dev.variants {
			vm[v.name] = v.entry
		}
		out[dev.name] = vm
	}
	return out
}

// Entries returns a flat ordered list, useful for validation.
func (d *Document) Entries() []FlatEntry {
	var out []FlatEntry
	for _, dev := range d.devices {
		for _, v := range dev.variants {
			out = append(out, FlatEntry{Device: dev.name, Variant: v.name, Entry: v.entry})
		}
	}
	return out
}

// FlatEntry is a device/variant/entry triple.
type FlatEntry struct {
	Device  string
	Variant string
	Entry   Entry
}
