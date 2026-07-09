package gitops

import (
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

// gitRun runs a git command in dir and fails the test on error.
func gitRun(t *testing.T, dir string, args ...string) string {
	t.Helper()
	cmd := exec.Command("git", args...)
	cmd.Dir = dir
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("git %v in %s: %v\n%s", args, dir, err, out)
	}
	return string(out)
}

func write(t *testing.T, path, content string) {
	t.Helper()
	if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
		t.Fatalf("write %s: %v", path, err)
	}
}

// setupRemoteAndClone creates a bare remote seeded with an initial commit on
// branch test, then clones it into a working repo. Returns the working repo
// path and the bare remote path.
func setupRemoteAndClone(t *testing.T) (workRepo, bareRemote string) {
	t.Helper()
	root := t.TempDir()
	bareRemote = filepath.Join(root, "remote.git")
	seed := filepath.Join(root, "seed")
	workRepo = filepath.Join(root, "work")

	gitRun(t, root, "init", "--bare", "-b", "test", bareRemote)

	// Seed the remote with an initial commit on branch test.
	gitRun(t, root, "clone", bareRemote, seed)
	gitRun(t, seed, "config", "user.name", "seed")
	gitRun(t, seed, "config", "user.email", "seed@test")
	if err := os.MkdirAll(filepath.Join(seed, "cyc"), 0o755); err != nil {
		t.Fatal(err)
	}
	write(t, filepath.Join(seed, "cyc", "firmware.json"), "{}")
	gitRun(t, seed, "add", "-A")
	gitRun(t, seed, "commit", "-m", "seed")
	gitRun(t, seed, "push", "origin", "HEAD:test")

	// Clone the working repo used by the Service.
	gitRun(t, root, "clone", "-b", "test", bareRemote, workRepo)
	gitRun(t, workRepo, "config", "user.name", "worker")
	gitRun(t, workRepo, "config", "user.email", "worker@test")
	return workRepo, bareRemote
}

// advanceRemote pushes an unrelated new commit to the remote branch to
// simulate another publisher moving origin/test forward.
func advanceRemote(t *testing.T, bareRemote string) {
	t.Helper()
	root := t.TempDir()
	other := filepath.Join(root, "other")
	gitRun(t, root, "clone", "-b", "test", bareRemote, other)
	gitRun(t, other, "config", "user.name", "other")
	gitRun(t, other, "config", "user.email", "other@test")
	write(t, filepath.Join(other, "cyc", "notes.txt"), "remote advanced")
	gitRun(t, other, "add", "-A")
	gitRun(t, other, "commit", "-m", "remote advance")
	gitRun(t, other, "push", "origin", "HEAD:test")
}

func newService(repo string) *Service {
	return New(Config{
		RepoRoot:        repo,
		AuthorName:      "firmware-bot",
		AuthorEmail:     "bot@test",
		Token:           "x", // not used against a local bare remote path
		AllowedBranches: []string{"test"},
	})
}

// TestPublishRebasesWhenRemoteAdvanced verifies that a publish still succeeds
// after origin/test moved forward with a non-conflicting change.
func TestPublishRebasesWhenRemoteAdvanced(t *testing.T) {
	work, bare := setupRemoteAndClone(t)
	// Local edit staged for publish.
	write(t, filepath.Join(work, "cyc", "firmware.json"), `{"Photon":true}`)

	// Remote advances with a non-conflicting file.
	advanceRemote(t, bare)

	svc := newService(work)
	res, err := svc.Publish(context.Background(), "test", "update firmware", "cyc")
	if err != nil {
		t.Fatalf("Publish should rebase and succeed, got: %v", err)
	}
	if !res.Pushed {
		t.Fatalf("expected Pushed=true, got %+v", res)
	}

	// Remote now contains both the advance and our change.
	verify := filepath.Join(t.TempDir(), "verify")
	gitRun(t, filepath.Dir(verify), "clone", "-b", "test", bare, verify)
	if _, err := os.Stat(filepath.Join(verify, "cyc", "notes.txt")); err != nil {
		t.Errorf("remote advance missing after publish: %v", err)
	}
	got, err := os.ReadFile(filepath.Join(verify, "cyc", "firmware.json"))
	if err != nil {
		t.Fatal(err)
	}
	if string(got) != `{"Photon":true}` {
		t.Errorf("firmware.json not published: %q", got)
	}
}

// TestPublishConflictReturnsRemoteConflict verifies that when the remote
// advanced with a conflicting change to the same file, Publish aborts the
// rebase and returns ErrRemoteConflict, leaving a clean worktree.
func TestPublishConflictReturnsRemoteConflict(t *testing.T) {
	work, bare := setupRemoteAndClone(t)
	write(t, filepath.Join(work, "cyc", "firmware.json"), `{"local":1}`)

	// Remote advances editing the same file with different content.
	root := t.TempDir()
	other := filepath.Join(root, "other")
	gitRun(t, root, "clone", "-b", "test", bare, other)
	gitRun(t, other, "config", "user.name", "other")
	gitRun(t, other, "config", "user.email", "other@test")
	write(t, filepath.Join(other, "cyc", "firmware.json"), `{"remote":2}`)
	gitRun(t, other, "add", "-A")
	gitRun(t, other, "commit", "-m", "remote conflict")
	gitRun(t, other, "push", "origin", "HEAD:test")

	svc := newService(work)
	_, err := svc.Publish(context.Background(), "test", "update firmware", "cyc")
	if !errors.Is(err, ErrRemoteConflict) {
		t.Fatalf("expected ErrRemoteConflict, got: %v", err)
	}

	// Worktree must be clean (rebase aborted).
	status := gitRun(t, work, "status", "--porcelain")
	if status != "" {
		t.Errorf("expected clean worktree after aborted rebase, got:\n%s", status)
	}
}
