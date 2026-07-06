package handlers

import (
	"net/http"

	"github.com/CYC-EBMX-Development/firmware/server/internal/httputil"
	"github.com/CYC-EBMX-Development/firmware/server/internal/updateinfo"
)

func (a *API) handleGetUpdateInfo(w http.ResponseWriter, r *http.Request) {
	file := r.URL.Query().Get("file")
	if file == "" {
		httputil.WriteError(w, http.StatusBadRequest, "file query param required")
		return
	}
	content, err := a.updateInfo.Read(file)
	if err != nil {
		httputil.WriteError(w, http.StatusNotFound, err.Error())
		return
	}
	httputil.WriteJSON(w, map[string]any{
		"file":    file,
		"content": content,
	})
}

type putUpdateInfoReq struct {
	File    string              `json:"file"`
	Content *updateinfo.Content `json:"content"`
}

func (a *API) handlePutUpdateInfo(w http.ResponseWriter, r *http.Request) {
	var req putUpdateInfoReq
	if !httputil.DecodeJSON(w, r, &req) {
		return
	}
	if req.File == "" || req.Content == nil {
		httputil.WriteError(w, http.StatusBadRequest, "file and content are required")
		return
	}
	if missing := req.Content.MissingRequiredLanguages(); len(missing) > 0 {
		httputil.WriteError(w, http.StatusBadRequest,
			"missing required languages: "+joinComma(missing))
		return
	}
	if err := a.updateInfo.Write(req.File, req.Content); err != nil {
		httputil.WriteError(w, http.StatusInternalServerError, err.Error())
		return
	}
	httputil.WriteJSON(w, map[string]any{"file": req.File})
}

func joinComma(s []string) string {
	out := ""
	for i, v := range s {
		if i > 0 {
			out += ", "
		}
		out += v
	}
	return out
}
