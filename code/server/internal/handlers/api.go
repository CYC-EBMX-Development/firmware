// Package handlers wires the HTTP API defined by the API contract.
package handlers

import (
	"context"
	"net/http"
	"path/filepath"
	"time"

	"github.com/CYC-EBMX-Development/firmware/server/internal/auth"
	"github.com/CYC-EBMX-Development/firmware/server/internal/config"
	"github.com/CYC-EBMX-Development/firmware/server/internal/firmware"
	"github.com/CYC-EBMX-Development/firmware/server/internal/gitops"
	"github.com/CYC-EBMX-Development/firmware/server/internal/httputil"
	"github.com/CYC-EBMX-Development/firmware/server/internal/updateinfo"
)

// API holds dependencies for all handlers.
type API struct {
	cfg        *config.Config
	auth       *auth.Authenticator
	fw         *firmware.Store
	updateInfo *updateinfo.Store
	git        *gitops.Service
}

// New builds the API with its dependencies.
func New(cfg *config.Config) *API {
	return &API{
		cfg:        cfg,
		auth:       auth.New(cfg.Username, cfg.Password, cfg.AuthSecret),
		fw:         firmware.NewStore(cfg.AbsTargetDir()),
		updateInfo: updateinfo.NewStore(cfg.AbsTargetDir()),
		git: gitops.New(gitops.Config{
			RepoRoot:        cfg.RepoRoot,
			AuthorName:      cfg.GitAuthorName,
			AuthorEmail:     cfg.GitAuthorEmail,
			Token:           cfg.GitToken,
			AllowedBranches: cfg.AllowedBranches,
		}),
	}
}

// Routes returns the configured HTTP handler.
func (a *API) Routes() http.Handler {
	mux := http.NewServeMux()

	// Public
	mux.HandleFunc("POST /api/login", a.handleLogin)

	// Protected
	protected := http.NewServeMux()
	protected.HandleFunc("POST /api/logout", a.handleLogout)
	protected.HandleFunc("GET /api/me", a.handleMe)
	protected.HandleFunc("GET /api/firmware", a.handleGetFirmware)
	protected.HandleFunc("PUT /api/firmware/entry", a.handleUpsertEntry)
	protected.HandleFunc("DELETE /api/firmware/entry", a.handleDeleteEntry)
	protected.HandleFunc("POST /api/firmware/upload", a.handleUpload)
	protected.HandleFunc("DELETE /api/firmware/upload", a.handleDeleteUploadedFirmware)
	protected.HandleFunc("GET /api/updateinfo", a.handleGetUpdateInfo)
	protected.HandleFunc("PUT /api/updateinfo", a.handlePutUpdateInfo)
	protected.HandleFunc("GET /api/branches", a.handleBranches)
	protected.HandleFunc("GET /api/status", a.handleStatus)
	protected.HandleFunc("POST /api/publish", a.handlePublish)
	protected.HandleFunc("POST /api/validate", a.handleValidate)

	mux.Handle("/api/", a.auth.Middleware(protected))
	return withCORS(mux)
}

func (a *API) targetPathspec() string {
	return filepath.ToSlash(a.cfg.TargetDir)
}

func reqCtx() (context.Context, context.CancelFunc) {
	return context.WithTimeout(context.Background(), 60*time.Second)
}

// withCORS allows the Vue dev server (different origin) to call the API.
func withCORS(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Access-Control-Allow-Origin", "*")
		w.Header().Set("Access-Control-Allow-Methods", "GET, POST, PUT, DELETE, OPTIONS")
		w.Header().Set("Access-Control-Allow-Headers", "Authorization, Content-Type")
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		next.ServeHTTP(w, r)
	})
}

var _ = httputil.WriteJSON // keep import used if handlers split across files
