package handlers

import (
	"errors"
	"log"
	"net/http"
	"os"
	"path/filepath"

	"github.com/CYC-EBMX-Development/firmware/server/internal/firmware"
	"github.com/CYC-EBMX-Development/firmware/server/internal/gitops"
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
	status, err := a.git.Status(ctx, a.cfg.DefaultBranch, a.targetPathspec())
	if err != nil {
		log.Printf("status check failed: %v", err)
		httputil.WriteError(w, http.StatusInternalServerError, "获取发布状态失败")
		return
	}
	if status.RemoteStatusError != nil {
		log.Printf("remote status check failed: %v", status.RemoteStatusError)
	}
	httputil.WriteJSON(w, map[string]any{
		"hasChanges":            status.HasChanges(),
		"changedPaths":          status.ChangedPaths,
		"ahead":                 status.Ahead,
		"behind":                status.Behind,
		"diverged":              status.Diverged,
		"needsSync":             status.NeedsSync,
		"remoteStatusAvailable": status.RemoteStatusAvailable,
	})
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
	if req.Branch != a.cfg.DefaultBranch {
		httputil.WriteError(w, http.StatusBadRequest, "仅允许发布到 "+a.cfg.DefaultBranch)
		return
	}

	ctx, cancel := reqCtx()
	defer cancel()
	status, err := a.git.Status(ctx, a.cfg.DefaultBranch, a.targetPathspec())
	if err != nil {
		log.Printf("publish status check failed: %v", err)
		httputil.WriteError(w, http.StatusInternalServerError, "发布失败")
		return
	}
	if status.RemoteStatusAvailable && !status.HasChanges() && status.Ahead == 0 {
		httputil.WriteError(w, http.StatusConflict, "没有可发布的改动")
		return
	}

	// Guard: never publish while firmware.md5 is out of sync.
	inSync, err := a.fw.MD5InSync()
	if err != nil {
		log.Printf("publish md5 check failed: %v", err)
		httputil.WriteError(w, http.StatusInternalServerError, "发布失败")
		return
	}
	if !inSync {
		httputil.WriteError(w, http.StatusConflict, "发布失败：固件校验未通过")
		return
	}

	if _, err := a.git.Publish(ctx, a.cfg.DefaultBranch, req.Message, a.targetPathspec()); err != nil {
		log.Printf("publish failed: %v", err)
		if errors.Is(err, gitops.ErrRemoteConflict) {
			httputil.WriteError(w, http.StatusConflict, "发布失败：远程分支已更新且与本次改动冲突，请刷新后重试")
			return
		}
		httputil.WriteError(w, http.StatusBadRequest, "发布失败")
		return
	}
	httputil.WriteJSON(w, map[string]any{"success": true})
}

func (a *API) handleValidate(w http.ResponseWriter, r *http.Request) {
	ok, err := a.validateFirmware()
	if err != nil {
		log.Printf("validation failed: %v", err)
		httputil.WriteError(w, http.StatusInternalServerError, "体检失败")
		return
	}
	httputil.WriteJSON(w, map[string]any{"ok": ok})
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

func (a *API) validateFirmware() (bool, error) {
	var issues []issue

	doc, err := a.fw.Read()
	if err != nil {
		return false, err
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
	return len(issues) == 0, nil
}
