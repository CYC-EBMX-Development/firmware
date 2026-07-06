// Command server runs the firmware management web platform backend API.
//
// It manages the test/cyc directory: firmware.json metadata, firmware uploads,
// MD5 computation, firmware.md5 sync, multilingual update notes, and branch
// publishing via git.
//
// Configuration is via environment variables (see internal/config).
package main

import (
	"log"
	"net/http"

	"github.com/CYC-EBMX-Development/firmware/server/internal/config"
	"github.com/CYC-EBMX-Development/firmware/server/internal/handlers"
)

func main() {
	cfg, err := config.Load()
	if err != nil {
		log.Fatalf("config: %v", err)
	}

	api := handlers.New(cfg)

	log.Printf("firmware management server starting on %s", cfg.Addr)
	log.Printf("repo root:   %s", cfg.RepoRoot)
	log.Printf("managing:    %s", cfg.AbsTargetDir())
	log.Printf("branches:    %v (default %s)", cfg.AllowedBranches, cfg.DefaultBranch)
	if cfg.GitToken == "" {
		log.Printf("WARNING: FW_GIT_TOKEN not set; /api/publish will be disabled")
	}

	srv := &http.Server{
		Addr:    cfg.Addr,
		Handler: api.Routes(),
	}
	log.Fatal(srv.ListenAndServe())
}
