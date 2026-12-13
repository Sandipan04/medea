// Command medea-server is the Medea hub: a tiny, zero-cgo Go service that
// handles auth, the catalog, watch progress, metadata proxying and short-lived
// S3 presigning. It never proxies video bytes.
//
// It also exposes a couple of small operational subcommands so an install can
// be bootstrapped without the web UI:
//
//	medea-server                     # run the HTTP server (default)
//	medea-server create-admin ...    # create/update an admin account
//	medea-server version             # print the version
package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"flag"
	"fmt"
	"log"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/Sandipan04/medea/server/internal/api"
	"github.com/Sandipan04/medea/server/internal/auth"
	"github.com/Sandipan04/medea/server/internal/db"
)

// version is the build version. Override at link time with:
//
//	go build -ldflags "-X main.version=1.2.3" ./cmd/medea-server
var version = "2.0.0"

const usage = `medea-server — Medea hub service

Usage:
  medea-server [serve]              Run the HTTP server (default).
  medea-server create-admin [flags] Create or update an admin account.
  medea-server version              Print the version and exit.
  medea-server help                 Show this help.

create-admin flags:
  --data-dir <path>   Directory holding medea.db (default ./data)
  --username <name>   Admin username (required)
  --password <pass>   Admin password, at least 6 characters (required)
`

type config struct {
	Addr      string
	DataDir   string
	JWTSecret string
	TMDBToken string
}

func main() {
	if len(os.Args) > 1 {
		switch os.Args[1] {
		case "create-admin":
			if err := runCreateAdmin(os.Args[2:]); err != nil {
				log.Fatalf("medea-server: create-admin: %v", err)
			}
			return
		case "version", "--version", "-version":
			fmt.Println("medea-server " + version)
			return
		case "serve", "run":
			// Explicit request to run the server; fall through.
		case "help", "-h", "--help":
			fmt.Print(usage)
			return
		default:
			fmt.Fprintf(os.Stderr, "medea-server: unknown command %q\n\n%s", os.Args[1], usage)
			os.Exit(2)
		}
	}

	runServer()
}

// runCreateAdmin opens the SQLite database under --data-dir, applies the
// schema, hashes the password and inserts or updates an admin account. It is
// safe to run repeatedly and leaves the server ready for a first app login.
func runCreateAdmin(args []string) error {
	fs := flag.NewFlagSet("create-admin", flag.ContinueOnError)
	fs.SetOutput(os.Stderr)
	dataDir := fs.String("data-dir", envOr("MEDEA_DATA_DIR", "./data"), "directory holding medea.db")
	username := fs.String("username", "", "admin username (required)")
	password := fs.String("password", "", "admin password, at least 6 characters (required)")
	fs.Usage = func() {
		fmt.Fprintln(fs.Output(), "Usage: medea-server create-admin --data-dir <path> --username <name> --password <pass>")
		fs.PrintDefaults()
	}
	if err := fs.Parse(args); err != nil {
		return err
	}
	if fs.NArg() > 0 {
		return fmt.Errorf("unexpected arguments: %s", strings.Join(fs.Args(), " "))
	}

	name := strings.TrimSpace(*username)
	if name == "" {
		return errors.New("--username is required")
	}
	if len(*password) < 6 {
		return errors.New("--password must be at least 6 characters")
	}
	dir := strings.TrimSpace(*dataDir)
	if dir == "" {
		return errors.New("--data-dir must not be empty")
	}

	if err := os.MkdirAll(dir, 0o750); err != nil {
		return fmt.Errorf("create data dir: %w", err)
	}

	database, err := db.Open(filepath.Join(dir, "medea.db"))
	if err != nil {
		return fmt.Errorf("open database: %w", err)
	}
	defer database.Close()

	hash, err := auth.HashPassword(*password)
	if err != nil {
		return err
	}

	created, err := database.UpsertAdmin(name, hash)
	if err != nil {
		return err
	}

	target := filepath.Join(dir, "medea.db")
	if created {
		fmt.Printf("medea-server: created admin user %q in %s\n", name, target)
	} else {
		fmt.Printf("medea-server: updated existing admin user %q in %s\n", name, target)
	}
	return nil
}

func runServer() {
	cfg := loadConfig()

	if err := os.MkdirAll(cfg.DataDir, 0o750); err != nil {
		log.Fatalf("medea-server: create data dir: %v", err)
	}

	secret := strings.TrimSpace(cfg.JWTSecret)
	if secret == "" {
		loaded, err := loadOrCreateSecret(filepath.Join(cfg.DataDir, "jwt.secret"))
		if err != nil {
			log.Fatalf("medea-server: jwt secret: %v", err)
		}
		secret = loaded
	}

	database, err := db.Open(filepath.Join(cfg.DataDir, "medea.db"))
	if err != nil {
		log.Fatalf("medea-server: open database: %v", err)
	}
	defer database.Close()

	jwtManager := auth.NewManager([]byte(secret), 7*24*time.Hour)
	handler := api.NewServer(database, jwtManager, cfg.TMDBToken, &http.Client{
		Timeout: 15 * time.Second,
	}).Handler()

	server := &http.Server{
		Addr:              cfg.Addr,
		Handler:           handler,
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       30 * time.Second,
		WriteTimeout:      60 * time.Second,
		IdleTimeout:       120 * time.Second,
		MaxHeaderBytes:    1 << 20,
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	go func() {
		log.Printf("medea-server listening on %s (data: %s)", cfg.Addr, cfg.DataDir)
		if err := server.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Fatalf("medea-server: listen: %v", err)
		}
	}()

	<-ctx.Done()
	log.Println("medea-server: shutting down")

	shutdownCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := server.Shutdown(shutdownCtx); err != nil {
		log.Printf("medea-server: graceful shutdown: %v", err)
	}
}

func loadConfig() config {
	return config{
		Addr:      envOr("MEDEA_ADDR", ":8080"),
		DataDir:   envOr("MEDEA_DATA_DIR", "./data"),
		JWTSecret: os.Getenv("MEDEA_JWT_SECRET"),
		TMDBToken: os.Getenv("TMDB_READ_TOKEN"),
	}
}

func envOr(key, fallback string) string {
	if value := strings.TrimSpace(os.Getenv(key)); value != "" {
		return value
	}
	return fallback
}

// loadOrCreateSecret reads a persisted JWT secret, generating a random one on
// first run. Storing it next to the database keeps sessions valid across
// restarts without any manual configuration.
func loadOrCreateSecret(path string) (string, error) {
	if data, err := os.ReadFile(path); err == nil {
		if secret := strings.TrimSpace(string(data)); secret != "" {
			return secret, nil
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return "", err
	}

	var raw [32]byte
	if _, err := rand.Read(raw[:]); err != nil {
		return "", err
	}
	secret := hex.EncodeToString(raw[:])
	if err := os.WriteFile(path, []byte(secret+"\n"), 0o600); err != nil {
		return "", err
	}
	return secret, nil
}
