package handlers

import (
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"

	"github.com/CYC-EBMX-Development/firmware/server/internal/firmware"
	"github.com/CYC-EBMX-Development/firmware/server/internal/httputil"
)

const maxUploadBytes = 64 << 20 // 64 MiB

func (a *API) handleUpload(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, maxUploadBytes)
	if err := r.ParseMultipartForm(maxUploadBytes); err != nil {
		httputil.WriteError(w, http.StatusBadRequest, "invalid upload: "+err.Error())
		return
	}
	file, header, err := r.FormFile("file")
	if err != nil {
		httputil.WriteError(w, http.StatusBadRequest, "missing file field")
		return
	}
	defer file.Close()

	name := filepath.Base(header.Filename)
	if err := validateBinName(name); err != nil {
		httputil.WriteError(w, http.StatusBadRequest, err.Error())
		return
	}

	dest := filepath.Join(a.cfg.AbsTargetDir(), name)
	if _, err := os.Stat(dest); err == nil {
		httputil.WriteError(w, http.StatusConflict, fmt.Sprintf("file %q already exists", name))
		return
	}

	tmp, err := os.CreateTemp(a.cfg.AbsTargetDir(), ".upload-*")
	if err != nil {
		httputil.WriteError(w, http.StatusInternalServerError, "cannot create temp file")
		return
	}
	tmpName := tmp.Name()
	defer os.Remove(tmpName)

	size, err := io.Copy(tmp, file)
	if err != nil {
		tmp.Close()
		httputil.WriteError(w, http.StatusInternalServerError, "write failed: "+err.Error())
		return
	}
	if err := tmp.Close(); err != nil {
		httputil.WriteError(w, http.StatusInternalServerError, "close failed: "+err.Error())
		return
	}

	md5sum, err := firmware.FileMD5(tmpName)
	if err != nil {
		httputil.WriteError(w, http.StatusInternalServerError, "md5 failed: "+err.Error())
		return
	}

	if err := os.Rename(tmpName, dest); err != nil {
		httputil.WriteError(w, http.StatusInternalServerError, "rename failed: "+err.Error())
		return
	}

	httputil.WriteJSON(w, map[string]any{
		"url":  name,
		"md5":  md5sum,
		"size": size,
	})
}

type deleteUploadedFirmwareReq struct {
	File string `json:"file"`
}

func (a *API) handleDeleteUploadedFirmware(w http.ResponseWriter, r *http.Request) {
	var req deleteUploadedFirmwareReq
	if !httputil.DecodeJSON(w, r, &req) {
		return
	}
	if err := validateBinName(req.File); err != nil {
		httputil.WriteError(w, http.StatusBadRequest, err.Error())
		return
	}

	deleted, err := a.fw.DeleteUnreferencedFirmware(req.File)
	if errors.Is(err, firmware.ErrFileReferenced) {
		httputil.WriteError(w, http.StatusConflict, "firmware file is already referenced by an entry")
		return
	}
	if err != nil {
		httputil.WriteError(w, http.StatusInternalServerError, err.Error())
		return
	}
	if !deleted {
		httputil.WriteError(w, http.StatusNotFound, "firmware file not found")
		return
	}
	httputil.WriteJSON(w, map[string]string{"file": req.File})
}

func validateBinName(name string) error {
	if name == "" {
		return fmt.Errorf("filename required")
	}
	if strings.Contains(name, "..") || strings.ContainsAny(name, "/\\") {
		return fmt.Errorf("invalid filename")
	}
	if !strings.HasSuffix(name, ".bin") {
		return fmt.Errorf("only .bin files are accepted")
	}
	return nil
}
