package main

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"testing"
	"time"

	"github.com/Sandipan04/medea/server/internal/api"
	"github.com/Sandipan04/medea/server/internal/auth"
	"github.com/Sandipan04/medea/server/internal/db"
)

// TestCreateAdminCommandEnablesLogin drives the create-admin subcommand and
// then proves the resulting account is usable through POST /api/auth/login,
// which is exactly what the mobile app performs on first launch.
func TestCreateAdminCommandEnablesLogin(t *testing.T) {
	dir := t.TempDir()

	if err := runCreateAdmin([]string{
		"--data-dir", dir,
		"--username", "admin",
		"--password", "secret123",
	}); err != nil {
		t.Fatalf("create-admin: %v", err)
	}

	database, err := db.Open(filepath.Join(dir, "medea.db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	defer database.Close()

	user, err := database.GetUserByUsername("admin")
	if err != nil {
		t.Fatalf("admin user not found: %v", err)
	}
	if user.Role != "admin" {
		t.Fatalf("role = %q, want admin", user.Role)
	}

	ts := httptest.NewServer(api.NewServer(
		database,
		auth.NewManager([]byte("test-secret"), time.Hour),
		"",
		nil,
	).Handler())
	defer ts.Close()

	body, err := json.Marshal(map[string]string{"username": "admin", "password": "secret123"})
	if err != nil {
		t.Fatalf("marshal login body: %v", err)
	}
	resp, err := http.Post(ts.URL+"/api/auth/login", "application/json", bytes.NewReader(body))
	if err != nil {
		t.Fatalf("login request: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("login status = %d, want 200", resp.StatusCode)
	}

	var payload struct {
		Token string `json:"token"`
		User  struct {
			Username string `json:"username"`
			Role     string `json:"role"`
		} `json:"user"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&payload); err != nil {
		t.Fatalf("decode login response: %v", err)
	}
	if payload.Token == "" {
		t.Fatalf("login returned an empty token")
	}
	if payload.User.Username != "admin" || payload.User.Role != "admin" {
		t.Fatalf("login user = %+v, want admin/admin", payload.User)
	}

	// Health must report that setup is complete once the admin exists.
	healthResp, err := http.Get(ts.URL + "/api/health")
	if err != nil {
		t.Fatalf("health request: %v", err)
	}
	defer healthResp.Body.Close()
	var health struct {
		Status     string `json:"status"`
		NeedsSetup bool   `json:"needsSetup"`
	}
	if err := json.NewDecoder(healthResp.Body).Decode(&health); err != nil {
		t.Fatalf("decode health: %v", err)
	}
	if health.Status != "ok" || health.NeedsSetup {
		t.Fatalf("health = %+v, want status=ok needsSetup=false", health)
	}

	// Re-running the command is idempotent: it updates the same account in
	// place rather than creating a duplicate, and the new password works.
	if err := runCreateAdmin([]string{
		"--data-dir", dir,
		"--username", "admin",
		"--password", "newsecret",
	}); err != nil {
		t.Fatalf("second create-admin: %v", err)
	}

	updated, err := database.GetUserByUsername("admin")
	if err != nil {
		t.Fatalf("admin after update: %v", err)
	}
	if updated.ID != user.ID {
		t.Fatalf("admin id changed on update: %q -> %q", user.ID, updated.ID)
	}
	if !auth.CheckPassword(updated.PasswordHash, "newsecret") {
		t.Fatalf("stored password hash does not match the new password")
	}

	count, err := database.CountUsers()
	if err != nil {
		t.Fatalf("count users: %v", err)
	}
	if count != 1 {
		t.Fatalf("user count = %d, want 1 (create-admin must not duplicate)", count)
	}
}
