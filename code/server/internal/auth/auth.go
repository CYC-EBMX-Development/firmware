// Package auth implements a minimal shared-credential login with HMAC-signed
// bearer tokens. Suitable for an internal, single-account tool.
package auth

import (
	"crypto/hmac"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"fmt"
	"net/http"
	"strings"
	"time"
)

// Authenticator validates credentials and issues/verifies tokens.
type Authenticator struct {
	username string
	password string
	secret   []byte
	ttl      time.Duration
}

// New creates an Authenticator.
func New(username, password, secret string) *Authenticator {
	return &Authenticator{
		username: username,
		password: password,
		secret:   []byte(secret),
		ttl:      12 * time.Hour,
	}
}

// Verify reports whether the credentials are valid (constant-time compare).
func (a *Authenticator) Verify(username, password string) bool {
	u := subtle.ConstantTimeCompare([]byte(username), []byte(a.username)) == 1
	p := subtle.ConstantTimeCompare([]byte(password), []byte(a.password)) == 1
	return u && p
}

// Issue creates a signed token of the form base64(username|expiryUnix).sig.
func (a *Authenticator) Issue(username string) string {
	exp := time.Now().Add(a.ttl).Unix()
	payload := fmt.Sprintf("%s|%d", username, exp)
	enc := base64.RawURLEncoding.EncodeToString([]byte(payload))
	return enc + "." + a.sign(enc)
}

// Validate parses and verifies a token, returning the username on success.
func (a *Authenticator) Validate(token string) (string, bool) {
	parts := strings.SplitN(token, ".", 2)
	if len(parts) != 2 {
		return "", false
	}
	enc, sig := parts[0], parts[1]
	if !hmac.Equal([]byte(sig), []byte(a.sign(enc))) {
		return "", false
	}
	raw, err := base64.RawURLEncoding.DecodeString(enc)
	if err != nil {
		return "", false
	}
	fields := strings.SplitN(string(raw), "|", 2)
	if len(fields) != 2 {
		return "", false
	}
	var exp int64
	if _, err := fmt.Sscanf(fields[1], "%d", &exp); err != nil {
		return "", false
	}
	if time.Now().Unix() > exp {
		return "", false
	}
	return fields[0], true
}

func (a *Authenticator) sign(msg string) string {
	mac := hmac.New(sha256.New, a.secret)
	mac.Write([]byte(msg))
	return base64.RawURLEncoding.EncodeToString(mac.Sum(nil))
}

type contextKey string

const userKey contextKey = "user"

// Middleware enforces a valid bearer token on protected routes.
func (a *Authenticator) Middleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		token := bearerToken(r)
		user, ok := a.Validate(token)
		if !ok {
			w.Header().Set("Content-Type", "application/json; charset=utf-8")
			w.WriteHeader(http.StatusUnauthorized)
			_, _ = w.Write([]byte(`{"code":401,"data":null,"message":"unauthorized"}`))
			return
		}
		r.Header.Set("X-Auth-User", user)
		next.ServeHTTP(w, r)
	})
}

func bearerToken(r *http.Request) string {
	h := r.Header.Get("Authorization")
	if strings.HasPrefix(h, "Bearer ") {
		return strings.TrimPrefix(h, "Bearer ")
	}
	return ""
}
