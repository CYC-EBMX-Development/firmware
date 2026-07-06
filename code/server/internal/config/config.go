package config

import (
	"fmt"
	"os"
	"path/filepath"
)

// Config holds runtime configuration for the firmware management server.
type Config struct {
	// Addr is the listen address, e.g. ":8080".
	Addr string

	// RepoRoot is the absolute path to the git repository root.
	RepoRoot string

	// TargetDir is the working directory (relative to RepoRoot) the server
	// manages. For this phase it is always "test/cyc".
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
//	FW_REPO_ROOT        repo root (default: two levels up from binary cwd)
//	FW_TARGET_DIR       managed dir relative to repo (default "test/cyc")
//	FW_USERNAME         login username (default "admin")
//	FW_PASSWORD         login password (required in production; default "admin")
//	FW_AUTH_SECRET      token signing secret (default dev secret)
//	FW_GIT_TOKEN        git token used to push (required for publish)
//	FW_GIT_AUTHOR_NAME  commit author name (default "firmware-bot")
//	FW_GIT_AUTHOR_EMAIL commit author email (default "firmware-bot@cyc.local")
//	FW_DEFAULT_BRANCH   default publish branch (default "dev")
func Load() (*Config, error) {
	repoRoot := env("FW_REPO_ROOT", "")
	if repoRoot == "" {
		wd, err := os.Getwd()
		if err != nil {
			return nil, fmt.Errorf("getwd: %w", err)
		}
		// Default assumes the server is run from server/ inside the repo.
		repoRoot = filepath.Dir(wd)
	}
	abs, err := filepath.Abs(repoRoot)
	if err != nil {
		return nil, fmt.Errorf("abs repo root: %w", err)
	}

	cfg := &Config{
		Addr:            env("FW_ADDR", ":8080"),
		RepoRoot:        abs,
		TargetDir:       env("FW_TARGET_DIR", "test/cyc"),
		Username:        env("FW_USERNAME", "admin"),
		Password:        env("FW_PASSWORD", "admin"),
		AuthSecret:      env("FW_AUTH_SECRET", "dev-insecure-secret-change-me"),
		GitToken:        env("FW_GIT_TOKEN", ""),
		GitAuthorName:   env("FW_GIT_AUTHOR_NAME", "firmware-bot"),
		GitAuthorEmail:  env("FW_GIT_AUTHOR_EMAIL", "firmware-bot@cyc.local"),
		AllowedBranches: []string{"dev", "main"},
		DefaultBranch:   env("FW_DEFAULT_BRANCH", "dev"),
	}

	if _, err := os.Stat(cfg.AbsTargetDir()); err != nil {
		return nil, fmt.Errorf("target dir %q not accessible: %w", cfg.AbsTargetDir(), err)
	}
	return cfg, nil
}

func env(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}
