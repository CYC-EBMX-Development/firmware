// Package gitops commits and pushes the managed directory to a selected branch
// using the git CLI. The push credential (token) is injected per-invocation and
// never persisted to disk.
package gitops

import (
	"bytes"
	"context"
	"crypto/md5"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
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

// StatusResult describes local publish worktree state relative to the remote
// branch tip.
type StatusResult struct {
	ChangedPaths          []string `json:"changedPaths"`
	Ahead                 int      `json:"ahead"`
	Behind                int      `json:"behind"`
	Diverged              bool     `json:"diverged"`
	NeedsSync             bool     `json:"needsSync"`
	RemoteStatusAvailable bool     `json:"remoteStatusAvailable"`
	RemoteStatusError     error    `json:"-"`
}

func (r StatusResult) HasChanges() bool {
	return len(r.ChangedPaths) > 0
}

// Status returns changed paths under pathspec plus ahead/behind counts against
// the latest remote branch tip.
func (s *Service) Status(ctx context.Context, branch, pathspec string) (*StatusResult, error) {
	changes, err := s.changedPaths(ctx, pathspec)
	if err != nil {
		return nil, err
	}
	result := &StatusResult{ChangedPaths: changes}
	if err := s.ensurePublishable(ctx, branch); err != nil {
		return nil, err
	}
	remoteURL, err := s.authedRemoteURL(ctx)
	if err != nil {
		return nil, err
	}
	if _, err := s.fetchBranch(ctx, remoteURL, branch); err != nil {
		result.RemoteStatusError = err
		return result, nil
	}
	ahead, behind, err := s.aheadBehindFetchHead(ctx)
	if err != nil {
		return nil, err
	}
	result.Ahead = ahead
	result.Behind = behind
	result.Diverged = ahead > 0 && behind > 0
	result.NeedsSync = behind > 0
	result.RemoteStatusAvailable = true
	return result, nil
}

func (s *Service) changedPaths(ctx context.Context, pathspec string) ([]string, error) {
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
	if err := s.ensurePublishable(ctx, branch); err != nil {
		return nil, err
	}

	remoteURL, err := s.authedRemoteURL(ctx)
	if err != nil {
		return nil, err
	}
	if _, err := s.fetchBranch(ctx, remoteURL, branch); err != nil {
		return nil, fmt.Errorf("git fetch: %w", err)
	}

	changes, err := s.changedPaths(ctx, pathspec)
	if err != nil {
		return nil, err
	}
	ahead, behind, err := s.aheadBehindFetchHead(ctx)
	if err != nil {
		return nil, err
	}

	// Recover a clean worktree that still has local publish commits (for
	// example after an earlier failed push/rebase): rebase those commits onto
	// the fetched remote tip and push them without creating an empty commit.
	if len(changes) == 0 {
		if ahead == 0 {
			return nil, fmt.Errorf("no changes to publish")
		}
		return s.rebaseAndPush(ctx, remoteURL, branch, pathspec)
	}

	preCommit, err := s.head(ctx)
	if err != nil {
		return nil, err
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

	res, err := s.rebaseAndPush(ctx, remoteURL, branch, pathspec)
	if err != nil && behind > 0 {
		// Keep the user's web edits publishable after a remote conflict instead
		// of leaving a clean but diverged local publish commit.
		if resetErr := s.resetSoft(ctx, preCommit); resetErr != nil {
			return nil, fmt.Errorf("%w; restore pending changes: %v", err, resetErr)
		}
	}
	return res, err
}

func (s *Service) ensurePublishable(ctx context.Context, branch string) error {
	if !s.allowed[branch] {
		return fmt.Errorf("branch %q not allowed", branch)
	}
	if s.token == "" {
		return fmt.Errorf("git token not configured (set FW_GIT_TOKEN)")
	}
	current, err := s.currentBranch(ctx)
	if err != nil {
		return err
	}
	if current != branch {
		return fmt.Errorf("server is on branch %q but publish targets %q; checkout the target branch first", current, branch)
	}
	return nil
}

func (s *Service) fetchBranch(ctx context.Context, remoteURL, branch string) (string, error) {
	refspec := branch + ":" + remoteTrackingRef(branch)
	if _, err := s.run(ctx, redact(s.token), "fetch", remoteURL, refspec); err != nil {
		return "", err
	}
	return s.head(ctx)
}

func (s *Service) aheadBehindFetchHead(ctx context.Context) (ahead, behind int, err error) {
	out, err := s.run(ctx, nil, "rev-list", "--left-right", "--count", "HEAD...FETCH_HEAD")
	if err != nil {
		return 0, 0, err
	}
	fields := strings.Fields(out)
	if len(fields) != 2 {
		return 0, 0, fmt.Errorf("parse ahead/behind counts: %q", strings.TrimSpace(out))
	}
	ahead, err = strconv.Atoi(fields[0])
	if err != nil {
		return 0, 0, fmt.Errorf("parse ahead count %q: %w", fields[0], err)
	}
	behind, err = strconv.Atoi(fields[1])
	if err != nil {
		return 0, 0, fmt.Errorf("parse behind count %q: %w", fields[1], err)
	}
	return ahead, behind, nil
}

func remoteTrackingRef(branch string) string {
	return "refs/remotes/origin/" + branch
}

func (s *Service) rebaseAndPush(ctx context.Context, remoteURL, branch, pathspec string) (*PublishResult, error) {
	if err := s.rebaseFetchHead(ctx, pathspec); err != nil {
		return nil, err
	}
	commit, err := s.head(ctx)
	if err != nil {
		return nil, err
	}

	if _, err := s.run(ctx, redact(s.token), "push", remoteURL, "HEAD:"+branch); err != nil {
		return &PublishResult{Branch: branch, Commit: commit, Pushed: false},
			fmt.Errorf("git push: %w", err)
	}

	return &PublishResult{Branch: branch, Commit: commit, Pushed: true}, nil
}

func (s *Service) rebaseFetchHead(ctx context.Context, pathspec string) error {
	rebaseArgs := []string{
		"-c", "user.name=" + s.authorName,
		"-c", "user.email=" + s.authorEmail,
		"rebase", "FETCH_HEAD",
	}
	for {
		if _, err := s.run(ctx, nil, rebaseArgs...); err == nil {
			return nil
		} else if !s.resolveGeneratedMD5Conflict(ctx, pathspec) {
			_, _ = s.run(ctx, nil, "rebase", "--abort")
			return fmt.Errorf("%w: %v", ErrRemoteConflict, err)
		}
		rebaseArgs = []string{"-c", "core.editor=true", "rebase", "--continue"}
	}
}

func (s *Service) resolveGeneratedMD5Conflict(ctx context.Context, pathspec string) bool {
	unmerged, err := s.unmergedPaths(ctx)
	if err != nil {
		return false
	}
	md5Path := filepath.ToSlash(filepath.Join(pathspec, "firmware.md5"))
	if len(unmerged) != 1 || unmerged[0] != md5Path {
		return false
	}
	sum, err := fileMD5(filepath.Join(s.repoRoot, pathspec, "firmware.json"))
	if err != nil {
		return false
	}
	if err := os.WriteFile(filepath.Join(s.repoRoot, md5Path), []byte(sum), 0o644); err != nil {
		return false
	}
	if _, err := s.run(ctx, nil, "add", "--", md5Path); err != nil {
		return false
	}
	return true
}

func (s *Service) unmergedPaths(ctx context.Context) ([]string, error) {
	out, err := s.run(ctx, nil, "diff", "--name-only", "--diff-filter=U")
	if err != nil {
		return nil, err
	}
	var paths []string
	for _, line := range strings.Split(strings.TrimSpace(out), "\n") {
		if strings.TrimSpace(line) != "" {
			paths = append(paths, filepath.ToSlash(strings.TrimSpace(line)))
		}
	}
	slices.Sort(paths)
	return paths, nil
}

func fileMD5(path string) (string, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer f.Close()
	h := md5.New()
	if _, err := io.Copy(h, f); err != nil {
		return "", err
	}
	return fmt.Sprintf("%x", h.Sum(nil)), nil
}

func (s *Service) head(ctx context.Context) (string, error) {
	hash, err := s.run(ctx, nil, "rev-parse", "HEAD")
	if err != nil {
		return "", err
	}
	return strings.TrimSpace(hash), nil
}

func (s *Service) resetSoft(ctx context.Context, commit string) error {
	_, err := s.run(ctx, nil, "reset", "--soft", commit)
	return err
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
