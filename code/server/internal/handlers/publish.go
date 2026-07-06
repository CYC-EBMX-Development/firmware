package handlers

import (
	"net/http"
	"os"
	"path/filepath"

	"github.com/CYC-EBMX-Development/firmware/server/internal/firmware"
	"github.com/CYC-EBMX-Development/firmware/server/internal/httputil"
)

func (a *API) handleBranches(w http.ResponseWriter, r *http.Request) {
	httputil.WriteJSON(w, map[string]any{
		"branches": a.cfg.AllowedBranches,
		"default":  a.cfg.DefaultBranch,
	})
}

func (a *API) handleStatus(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := reqCtx()
	defer cancel()
	changes, err := a.git.Status(ctx, a.targetPathspec())
	if err != nil {
		httputil.WriteError(w, http.StatusInternalServerError, err.Error())
		return
	}
	if changes == nil {
		changes = []string{}
	}
	httputil.WriteJSON(w, map[string]any{"changes": changes})
}

type publishReq struct {
	Branch  string `json:"branch"`
	Message string `json:"message"`
}

func (a *API) handlePublish(w http.ResponseWriter, r *http.Request) {
	var req publishReq
	if !httputil.DecodeJSON(w, r, &req) {
		return
	}
	if req.Branch == "" {
		req.Branch = a.cfg.DefaultBranch
	}

	// Guard: never publish while firmware.md5 is out of sync.
	inSync, err := a.fw.MD5InSync()
	if err != nil {
		httputil.WriteError(w, http.StatusInternalServerError, "md5 check failed: "+err.Error())
		return
	}
	if !inSync {
		httputil.WriteError(w, http.StatusConflict, "firmware.md5 is out of sync with firmware.json; re-save before publishing")
		return
	}

	ctx, cancel := reqCtx()
	defer cancel()
	result, err := a.git.Publish(ctx, req.Branch, req.Message, a.targetPathspec())
	if err != nil {
		httputil.WriteError(w, http.StatusBadRequest, err.Error())
		return
	}
	httputil.WriteJSON(w, result)
}

type issue struct {
	Type     string `json:"type"`
	Target   string `json:"target,omitempty"`
	File     string `json:"file,omitempty"`
	Device   string `json:"device,omitempty"`
	Variant  string `json:"variant,omitempty"`
	Expected string `json:"expected,omitempty"`
	Actual   string `json:"actual,omitempty"`
}

func (a *API) handleValidate(w http.ResponseWriter, r *http.Request) {
	var issues []issue

	doc, err := a.fw.Read()
	if err != nil {
		httputil.WriteError(w, http.StatusInternalServerError, err.Error())
		return
	}

	dir := a.cfg.AbsTargetDir()
	for _, fe := range doc.Entries() {
		binPath := filepath.Join(dir, fe.Entry.URL)
		if _, err := os.Stat(binPath); err != nil {
			issues = append(issues, issue{Type: "missing_bin", Target: fe.Entry.URL, Device: fe.Device, Variant: fe.Variant})
			continue
		}
		actual, err := firmware.FileMD5(binPath)
		if err != nil {
			issues = append(issues, issue{Type: "md5_error", Target: fe.Entry.URL})
			continue
		}
		if actual != fe.Entry.MD5 {
			issues = append(issues, issue{
				Type: "md5_mismatch", Target: fe.Entry.URL,
				Device: fe.Device, Variant: fe.Variant,
				Expected: fe.Entry.MD5, Actual: actual,
			})
		}
		if fe.Entry.UpdateInfoFile != "" && !a.updateInfo.Exists(fe.Entry.UpdateInfoFile) {
			issues = append(issues, issue{Type: "missing_updateinfo", File: fe.Entry.UpdateInfoFile, Device: fe.Device, Variant: fe.Variant})
		}
	}

	inSync, err := a.fw.MD5InSync()
	if err != nil {
		issues = append(issues, issue{Type: "md5_file_error"})
	} else if !inSync {
		issues = append(issues, issue{Type: "md5_file_out_of_sync", Target: "firmware.md5"})
	}

	if issues == nil {
		issues = []issue{}
	}
	httputil.WriteJSON(w, map[string]any{
		"ok":     len(issues) == 0,
		"issues": issues,
	})
}
