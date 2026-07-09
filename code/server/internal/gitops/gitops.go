// Package gitops commits and pushes the managed directory to a selected branch
// using the git CLI. The push credential (token) is injected per-invocation and
// never persisted to disk.
package gitops

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os/exec"
	"strings"
	"time"
)

// ErrRemoteConflict indicates the remote branch advanced with changes that
// conflict with the current publish, so it could not be rebased automatically.
var ErrRemoteConflict = errors.New("remote branch advanced with conflicting changes")

// Service performs git operations for the repository.
type Service struct {
	repoRoot    string
	authorName  string
	authorEmail string
	token       string
	allowed     map[string]bool
}

// Config configures a Service.
type Config struct {
	RepoRoot        string
	AuthorName      string
	AuthorEmail     string
	Token           string
	AllowedBranches []string
}

// New creates a git operations Service.
func New(c Config) *Service {
	allowed := make(map[string]bool, len(c.AllowedBranches))
	for _, b := range c.AllowedBranches {
		allowed[b] = true
	}
	return &Service{
		repoRoot:    c.RepoRoot,
		authorName:  c.AuthorName,
		authorEmail: c.AuthorEmail,
		token:       c.Token,
		allowed:     allowed,
	}
}

// PublishResult describes the outcome of a publish.
type PublishResult struct {
	Branch string `json:"branch"`
	Commit string `json:"commit"`
	Pushed bool   `json:"pushed"`
}

// Status returns the list of changed paths under pathspec relative to HEAD.
func (s *Service) Status(ctx context.Context, pathspec string) ([]string, error) {
	out, err := s.run(ctx, nil, "status", "--porcelain", "--", pathspec)
	if err != nil {
		return nil, err
	}
	var files []string
	for _, line := range strings.Split(strings.TrimRight(out, "\n"), "\n") {
		if strings.TrimSpace(line) == "" {
			continue
		}
		// porcelain format: "XY path"
		if len(line) > 3 {
			files = append(files, strings.TrimSpace(line[3:]))
		}
	}
	return files, nil
}

// Publish stages pathspec, commits with message, and pushes to branch.
func (s *Service) Publish(ctx context.Context, branch, message, pathspec string) (*PublishResult, error) {
	if !s.allowed[branch] {
		return nil, fmt.Errorf("branch %q not allowed", branch)
	}
	if s.token == "" {
		return nil, fmt.Errorf("git token not configured (set FW_GIT_TOKEN)")
	}

	current, err := s.currentBranch(ctx)
	if err != nil {
		return nil, err
	}
	if current != branch {
		return nil, fmt.Errorf("server is on branch %q but publish targets %q; checkout the target branch first", current, branch)
	}

	if _, err := s.run(ctx, nil, "add", "--", pathspec); err != nil {
		return nil, fmt.Errorf("git add: %w", err)
	}

	staged, err := s.run(ctx, nil, "diff", "--cached", "--name-only", "--", pathspec)
	if err != nil {
		return nil, err
	}
	if strings.TrimSpace(staged) == "" {
		return nil, fmt.Errorf("no changes to publish")
	}

	if message == "" {
		message = fmt.Sprintf("chore(firmware): update %s via web platform (%s)", pathspec, time.Now().Format(time.RFC3339))
	}
	commitArgs := []string{
		"-c", "user.name=" + s.authorName,
		"-c", "user.email=" + s.authorEmail,
		"commit", "-m", message, "--", pathspec,
	}
	if _, err := s.run(ctx, nil, commitArgs...); err != nil {
		return nil, fmt.Errorf("git commit: %w", err)
	}

	hash, err := s.run(ctx, nil, "rev-parse", "HEAD")
	if err != nil {
		return nil, err
	}
	commit := strings.TrimSpace(hash)

	remoteURL, err := s.authedRemoteURL(ctx)
	if err != nil {
		return nil, err
	}

	// Sync with the remote tip before pushing so the push fast-forwards even
	// if origin advanced since this worktree last synced. Fetch into
	// FETCH_HEAD (without touching local tracking refs) and rebase the new
	// commit on top. On conflict, abort to keep the worktree clean and surface
	// a retryable error.
	if _, err := s.run(ctx, redact(s.token), "fetch", remoteURL, branch); err != nil {
		return nil, fmt.Errorf("git fetch: %w", err)
	}
	rebaseArgs := []string{
		"-c", "user.name=" + s.authorName,
		"-c", "user.email=" + s.authorEmail,
		"rebase", "FETCH_HEAD",
	}
	if _, err := s.run(ctx, nil, rebaseArgs...); err != nil {
		_, _ = s.run(ctx, nil, "rebase", "--abort")
		return nil, fmt.Errorf("%w: %v", ErrRemoteConflict, err)
	}

	// The rebase may have rewritten the commit onto a new base.
	hash, err = s.run(ctx, nil, "rev-parse", "HEAD")
	if err != nil {
		return nil, err
	}
	commit = strings.TrimSpace(hash)

	if _, err := s.run(ctx, redact(s.token), "push", remoteURL, "HEAD:"+branch); err != nil {
		return &PublishResult{Branch: branch, Commit: commit, Pushed: false},
			fmt.Errorf("git push: %w", err)
	}

	return &PublishResult{Branch: branch, Commit: commit, Pushed: true}, nil
}

func (s *Service) currentBranch(ctx context.Context) (string, error) {
	out, err := s.run(ctx, nil, "rev-parse", "--abbrev-ref", "HEAD")
	if err != nil {
		return "", err
	}
	return strings.TrimSpace(out), nil
}

// authedRemoteURL converts the origin URL into an HTTPS URL with the token
// embedded, so push uses the credential without persisting it.
func (s *Service) authedRemoteURL(ctx context.Context) (string, error) {
	out, err := s.run(ctx, nil, "remote", "get-url", "origin")
	if err != nil {
		return "", err
	}
	origin := strings.TrimSpace(out)
	// Local path or file:// remotes need no credential injection; use as-is.
	// This also keeps local/self-hosted setups and tests working.
	if isLocalRemote(origin) {
		return origin, nil
	}
	host, path, ok := parseRemote(origin)
	if !ok {
		return "", fmt.Errorf("unsupported remote url: %s", origin)
	}
	return fmt.Sprintf("https://x-access-token:%s@%s/%s", s.token, host, path), nil
}

// isLocalRemote reports whether origin is a local filesystem path or a
// file:// URL, which git can fetch/push directly without a credential.
func isLocalRemote(origin string) bool {
	return strings.HasPrefix(origin, "/") ||
		strings.HasPrefix(origin, "./") ||
		strings.HasPrefix(origin, "../") ||
		strings.HasPrefix(origin, "file://")
}

// parseRemote extracts host and "owner/repo.git" from common remote formats:
//
//	git@github.com:owner/repo.git
//	https://github.com/owner/repo.git
func parseRemote(url string) (host, path string, ok bool) {
	switch {
	case strings.HasPrefix(url, "git@"):
		rest := strings.TrimPrefix(url, "git@")
		parts := strings.SplitN(rest, ":", 2)
		if len(parts) != 2 {
			return "", "", false
		}
		return parts[0], parts[1], true
	case strings.HasPrefix(url, "https://"):
		rest := strings.TrimPrefix(url, "https://")
		// strip any embedded credentials
		if at := strings.LastIndex(rest, "@"); at != -1 {
			rest = rest[at+1:]
		}
		parts := strings.SplitN(rest, "/", 2)
		if len(parts) != 2 {
			return "", "", false
		}
		return parts[0], parts[1], true
	default:
		return "", "", false
	}
}

// run executes a git command in the repo root. If redactStr is non-empty it is
// masked from any error output.
func (s *Service) run(ctx context.Context, redactStr any, args ...string) (string, error) {
	cmd := exec.CommandContext(ctx, "git", args...)
	cmd.Dir = s.repoRoot
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	err := cmd.Run()
	if err != nil {
		msg := stderr.String()
		if r, ok := redactStr.(string); ok && r != "" {
			msg = strings.ReplaceAll(msg, r, "***")
		}
		return "", fmt.Errorf("%v: %s", err, strings.TrimSpace(msg))
	}
	return stdout.String(), nil
}

// redact returns the token string so run can mask it from error output.
func redact(token string) string { return token }
