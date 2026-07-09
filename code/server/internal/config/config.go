package config

import (
	"bytes"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
)

// Config holds runtime configuration for the firmware management server.
type Config struct {
	// Addr is the listen address, e.g. ":8080".
	Addr string

	// RepoRoot is the absolute path to the git worktree used for managed
	// firmware data and publishing.
	RepoRoot string

	// SourceRepoRoot is the absolute path to the repository that contains the
	// management platform source code.
	SourceRepoRoot string

	// PublishWorktreeRoot is the absolute path to the target-branch worktree used
	// for firmware data writes and publishing.
	PublishWorktreeRoot string

	// TargetDir is the working directory (relative to RepoRoot) the server
	// manages. For this phase it is always "cyc".
	TargetDir string

	// Auth credentials for the single shared login.
	Username string
	Password string

	// AuthSecret signs session tokens.
	AuthSecret string

	// Git settings.
	GitToken        string
	GitAuthorName   string
	GitAuthorEmail  string
	AllowedBranches []string
	DefaultBranch   string
}

// AbsTargetDir returns the absolute path of the managed directory.
func (c *Config) AbsTargetDir() string {
	return filepath.Join(c.RepoRoot, c.TargetDir)
}

// Load builds a Config from environment variables with sensible defaults.
//
// Env vars:
//
//	FW_ADDR             listen addr (default ":8080")
//	FW_REPO_ROOT        source repo root (default: two levels up from binary cwd)
//	FW_PUBLISH_WORKTREE target-branch worktree path (default: sibling firmware-<branch>-worktree)
//	FW_TARGET_DIR       managed dir relative to repo (default "cyc")
//	FW_USERNAME         login username (default "admin")
//	FW_PASSWORD         login password (required in production; default "admin")
//	FW_AUTH_SECRET      token signing secret (default dev secret)
//	FW_GIT_TOKEN        git token used to push (required)
//	FW_GIT_AUTHOR_NAME  commit author name (default "firmware-bot")
//	FW_GIT_AUTHOR_EMAIL commit author email (default "firmware-bot@cyc.local")
//	FW_DEFAULT_BRANCH   default publish branch (default "test")
func Load() (*Config, error) {
	sourceRepoRoot := env("FW_REPO_ROOT", "")
	if sourceRepoRoot == "" {
		wd, err := os.Getwd()
		if err != nil {
			return nil, fmt.Errorf("getwd: %w", err)
		}
		// Default assumes the server is run from code/server inside the repo.
		sourceRepoRoot = filepath.Dir(filepath.Dir(wd))
	}
	sourceAbs, err := filepath.Abs(sourceRepoRoot)
	if err != nil {
		return nil, fmt.Errorf("abs source repo root: %w", err)
	}

	gitToken := env("FW_GIT_TOKEN", "")
	if gitToken == "" {
		return nil, fmt.Errorf("FW_GIT_TOKEN is required")
	}

	defaultBranch := env("FW_DEFAULT_BRANCH", "test")
	if defaultBranch == "" {
		return nil, fmt.Errorf("FW_DEFAULT_BRANCH must not be empty")
	}

	worktreeRoot := env("FW_PUBLISH_WORKTREE", "")
	if worktreeRoot == "" {
		worktreeRoot = filepath.Join(filepath.Dir(sourceAbs), filepath.Base(sourceAbs)+"-"+defaultBranch+"-worktree")
	}
	worktreeAbs, err := filepath.Abs(worktreeRoot)
	if err != nil {
		return nil, fmt.Errorf("abs publish worktree: %w", err)
	}
	if err := ensureWorktree(sourceAbs, worktreeAbs, defaultBranch); err != nil {
		return nil, err
	}

	cfg := &Config{
		Addr:                env("FW_ADDR", ":8080"),
		RepoRoot:            worktreeAbs,
		SourceRepoRoot:      sourceAbs,
		PublishWorktreeRoot: worktreeAbs,
		TargetDir:           env("FW_TARGET_DIR", "cyc"),
		Username:            env("FW_USERNAME", "admin"),
		Password:            env("FW_PASSWORD", "admin"),
		AuthSecret:          env("FW_AUTH_SECRET", "dev-insecure-secret-change-me"),
		GitToken:            gitToken,
		GitAuthorName:       env("FW_GIT_AUTHOR_NAME", "firmware-bot"),
		GitAuthorEmail:      env("FW_GIT_AUTHOR_EMAIL", "firmware-bot@cyc.local"),
		AllowedBranches:     []string{defaultBranch},
		DefaultBranch:       defaultBranch,
	}

	if _, err := os.Stat(cfg.AbsTargetDir()); err != nil {
		return nil, fmt.Errorf("target dir %q not accessible: %w", cfg.AbsTargetDir(), err)
	}
	return cfg, nil
}

func ensureWorktree(sourceRepoRoot, worktreeRoot, branch string) error {
	if isGitWorktree(worktreeRoot) {
		current, err := gitOutput(worktreeRoot, "rev-parse", "--abbrev-ref", "HEAD")
		if err != nil {
			return fmt.Errorf("inspect publish worktree: %w", err)
		}
		if strings.TrimSpace(current) != branch {
			return fmt.Errorf("publish worktree %q must be on %q branch", worktreeRoot, branch)
		}
		return nil
	}

	// Drop stale worktree registrations (e.g. a previously removed directory)
	// so a fresh add for the same branch is not blocked.
	_, _ = gitOutput(sourceRepoRoot, "worktree", "prune")

	if err := os.MkdirAll(filepath.Dir(worktreeRoot), 0o755); err != nil {
		return fmt.Errorf("create publish worktree parent: %w", err)
	}

	// Use the existing local branch when present; otherwise create it from the
	// remote tracking branch.
	if branchExists(sourceRepoRoot, branch) {
		if _, err := gitOutput(sourceRepoRoot, "worktree", "add", worktreeRoot, branch); err != nil {
			return fmt.Errorf("create %s publish worktree: %w", branch, err)
		}
		return nil
	}
	if _, err := gitOutput(sourceRepoRoot, "worktree", "add", "-b", branch, worktreeRoot, "origin/"+branch); err != nil {
		return fmt.Errorf("create %s publish worktree: %w", branch, err)
	}
	return nil
}

func branchExists(repoRoot, branch string) bool {
	_, err := gitOutput(repoRoot, "rev-parse", "--verify", "--quiet", "refs/heads/"+branch)
	return err == nil
}

func isGitWorktree(dir string) bool {
	if _, err := os.Stat(filepath.Join(dir, ".git")); err == nil {
		return true
	}
	return false
}

func gitOutput(dir string, args ...string) (string, error) {
	cmd := exec.Command("git", args...)
	cmd.Dir = dir
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	if err := cmd.Run(); err != nil {
		return "", fmt.Errorf("%v: %s", err, strings.TrimSpace(stderr.String()))
	}
	return stdout.String(), nil
}

func env(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}
