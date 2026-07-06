package handlers

import (
	"net/http"
	"strings"

	"github.com/CYC-EBMX-Development/firmware/server/internal/firmware"
	"github.com/CYC-EBMX-Development/firmware/server/internal/httputil"
)

func (a *API) handleGetFirmware(w http.ResponseWriter, r *http.Request) {
	doc, err := a.fw.Read()
	if err != nil {
		httputil.WriteError(w, http.StatusInternalServerError, err.Error())
		return
	}
	httputil.WriteJSON(w, map[string]any{"firmware": doc.ToMap()})
}

type upsertEntryReq struct {
	Device  string         `json:"device"`
	Variant string         `json:"variant"`
	Entry   firmware.Entry `json:"entry"`
}

func (a *API) handleUpsertEntry(w http.ResponseWriter, r *http.Request) {
	var req upsertEntryReq
	if !httputil.DecodeJSON(w, r, &req) {
		return
	}
	if strings.TrimSpace(req.Device) == "" || strings.TrimSpace(req.Variant) == "" {
		httputil.WriteError(w, http.StatusBadRequest, "device and variant are required")
		return
	}
	if msg := validateEntry(req.Entry); msg != "" {
		httputil.WriteError(w, http.StatusBadRequest, msg)
		return
	}
	doc, err := a.fw.UpsertEntry(req.Device, req.Variant, req.Entry)
	if err != nil {
		httputil.WriteError(w, http.StatusInternalServerError, err.Error())
		return
	}
	httputil.WriteJSON(w, map[string]any{"firmware": doc.ToMap()})
}

type deleteEntryReq struct {
	Device  string `json:"device"`
	Variant string `json:"variant"`
}

func (a *API) handleDeleteEntry(w http.ResponseWriter, r *http.Request) {
	var req deleteEntryReq
	if !httputil.DecodeJSON(w, r, &req) {
		return
	}
	if strings.TrimSpace(req.Device) == "" || strings.TrimSpace(req.Variant) == "" {
		httputil.WriteError(w, http.StatusBadRequest, "device and variant are required")
		return
	}
	doc, res, err := a.fw.DeleteEntry(req.Device, req.Variant)
	if err != nil {
		httputil.WriteError(w, http.StatusInternalServerError, err.Error())
		return
	}
	if res.Removed == nil {
		httputil.WriteError(w, http.StatusNotFound, "entry not found")
		return
	}
	httputil.WriteJSON(w, map[string]any{
		"firmware":     doc.ToMap(),
		"deletedFiles": res.DeletedFiles,
	})
}

func validateEntry(e firmware.Entry) string {
	if strings.TrimSpace(e.Latest) == "" {
		return "entry.latest is required"
	}
	if strings.TrimSpace(e.URL) == "" {
		return "entry.url is required"
	}
	if !isLowerHexMD5(e.MD5) {
		return "entry.md5 must be a 32-char lowercase hex string"
	}
	if e.UpdateInfoFile != "" && !strings.HasSuffix(e.UpdateInfoFile, ".json") {
		return "entry.updateInfoFile must end with .json"
	}
	return ""
}

func isLowerHexMD5(s string) bool {
	if len(s) != 32 {
		return false
	}
	for _, c := range s {
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}
