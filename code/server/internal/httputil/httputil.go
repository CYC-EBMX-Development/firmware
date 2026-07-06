// Package httputil provides the shared JSON envelope and helpers used by all
// API handlers, following the API contract:
//
//	success: { "code": 0, "data": {...}, "message": "ok" }
//	failure: { "code": <non-zero>, "data": null, "message": "..." }
package httputil

import (
	"encoding/json"
	"net/http"
)

type envelope struct {
	Code    int    `json:"code"`
	Data    any    `json:"data"`
	Message string `json:"message"`
}

// WriteJSON writes a success envelope with HTTP 200.
func WriteJSON(w http.ResponseWriter, data any) {
	write(w, http.StatusOK, envelope{Code: 0, Data: data, Message: "ok"})
}

// WriteError writes a failure envelope. The HTTP status and body code match.
func WriteError(w http.ResponseWriter, status int, message string) {
	write(w, status, envelope{Code: status, Data: nil, Message: message})
}

func write(w http.ResponseWriter, status int, e envelope) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(e)
}

// DecodeJSON decodes the request body into v, returning false (and writing a
// 400 error) on failure.
func DecodeJSON(w http.ResponseWriter, r *http.Request, v any) bool {
	dec := json.NewDecoder(r.Body)
	dec.DisallowUnknownFields()
	if err := dec.Decode(v); err != nil {
		WriteError(w, http.StatusBadRequest, "invalid request body: "+err.Error())
		return false
	}
	return true
}
