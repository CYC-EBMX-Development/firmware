package handlers

import (
	"net/http"

	"github.com/CYC-EBMX-Development/firmware/server/internal/httputil"
)

type loginReq struct {
	Username string `json:"username"`
	Password string `json:"password"`
}

func (a *API) handleLogin(w http.ResponseWriter, r *http.Request) {
	var req loginReq
	if !httputil.DecodeJSON(w, r, &req) {
		return
	}
	if !a.auth.Verify(req.Username, req.Password) {
		httputil.WriteError(w, http.StatusUnauthorized, "invalid username or password")
		return
	}
	token := a.auth.Issue(req.Username)
	httputil.WriteJSON(w, map[string]string{
		"token":    token,
		"username": req.Username,
	})
}

func (a *API) handleLogout(w http.ResponseWriter, r *http.Request) {
	// Stateless tokens: logout is a client-side discard. Acknowledge.
	httputil.WriteJSON(w, nil)
}

func (a *API) handleMe(w http.ResponseWriter, r *http.Request) {
	httputil.WriteJSON(w, map[string]string{
		"username": r.Header.Get("X-Auth-User"),
	})
}
