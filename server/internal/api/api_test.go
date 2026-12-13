package api_test

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/Sandipan04/medea/server/internal/api"
	"github.com/Sandipan04/medea/server/internal/auth"
	"github.com/Sandipan04/medea/server/internal/db"
)

type testEnv struct {
	server *httptest.Server
	db     *db.DB
}

func newTestEnv(t *testing.T) *testEnv {
	t.Helper()
	dir := t.TempDir()
	database, err := db.Open(filepath.Join(dir, "medea.db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	manager := auth.NewManager([]byte("test-secret"), time.Hour)
	srv := api.NewServer(database, manager, "", nil)
	ts := httptest.NewServer(srv.Handler())

	t.Cleanup(func() {
		ts.Close()
		database.Close()
	})
	return &testEnv{server: ts, db: database}
}

// do performs an HTTP request, optionally with a JSON body and bearer token,
// and returns the status code and raw response body.
func (e *testEnv) do(t *testing.T, method, path, token string, body any) (int, []byte) {
	t.Helper()
	var reader io.Reader
	if body != nil {
		encoded, err := json.Marshal(body)
		if err != nil {
			t.Fatalf("marshal body: %v", err)
		}
		reader = bytes.NewReader(encoded)
	}
	req, err := http.NewRequest(method, e.server.URL+path, reader)
	if err != nil {
		t.Fatalf("new request: %v", err)
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("do request: %v", err)
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatalf("read body: %v", err)
	}
	return resp.StatusCode, data
}

func (e *testEnv) setupAdmin(t *testing.T) string {
	t.Helper()
	status, body := e.do(t, http.MethodPost, "/api/auth/setup", "", map[string]string{
		"username": "admin",
		"password": "password123",
	})
	if status != http.StatusCreated {
		t.Fatalf("setup status = %d, body = %s", status, body)
	}
	return e.login(t, "admin", "password123")
}

func (e *testEnv) login(t *testing.T, username, password string) string {
	t.Helper()
	status, body := e.do(t, http.MethodPost, "/api/auth/login", "", map[string]string{
		"username": username,
		"password": password,
	})
	if status != http.StatusOK {
		t.Fatalf("login status = %d, body = %s", status, body)
	}
	var payload struct {
		Token string `json:"token"`
	}
	if err := json.Unmarshal(body, &payload); err != nil {
		t.Fatalf("decode login: %v", err)
	}
	if payload.Token == "" {
		t.Fatalf("login returned an empty token")
	}
	return payload.Token
}

func (e *testEnv) createUser(t *testing.T, adminToken, username, role string) {
	t.Helper()
	status, body := e.do(t, http.MethodPost, "/api/admin/users", adminToken, map[string]string{
		"username": username,
		"password": "password123",
		"role":     role,
	})
	if status != http.StatusCreated {
		t.Fatalf("create user %s status = %d, body = %s", username, status, body)
	}
}

func decodeJSONMap(t *testing.T, data []byte) map[string]any {
	t.Helper()
	var out map[string]any
	if err := json.Unmarshal(data, &out); err != nil {
		t.Fatalf("decode json (%s): %v", data, err)
	}
	return out
}

func TestAuthFlowAndAdminEnforcement(t *testing.T) {
	env := newTestEnv(t)

	// First run: no users yet.
	status, body := env.do(t, http.MethodGet, "/api/health", "", nil)
	if status != http.StatusOK {
		t.Fatalf("health status = %d", status)
	}
	health := decodeJSONMap(t, body)
	if health["needsSetup"] != true {
		t.Fatalf("needsSetup = %v, want true", health["needsSetup"])
	}

	adminToken := env.setupAdmin(t)

	// Setup is one-shot.
	status, _ = env.do(t, http.MethodPost, "/api/auth/setup", "", map[string]string{
		"username": "second",
		"password": "password123",
	})
	if status != http.StatusConflict {
		t.Fatalf("second setup status = %d, want 409", status)
	}

	// Health reflects the completed setup.
	_, body = env.do(t, http.MethodGet, "/api/health", "", nil)
	if decodeJSONMap(t, body)["needsSetup"] != false {
		t.Fatalf("needsSetup should be false after setup")
	}

	// /me resolves the admin from the JWT.
	status, body = env.do(t, http.MethodGet, "/api/auth/me", adminToken, nil)
	if status != http.StatusOK {
		t.Fatalf("me status = %d, body = %s", status, body)
	}
	me := decodeJSONMap(t, body)
	if me["username"] != "admin" || me["role"] != "admin" {
		t.Fatalf("me = %v", me)
	}

	// Invalid token is rejected.
	status, _ = env.do(t, http.MethodGet, "/api/auth/me", "not-a-real-token", nil)
	if status != http.StatusUnauthorized {
		t.Fatalf("invalid token status = %d, want 401", status)
	}

	// Non-admin gets 403 on admin routes.
	env.createUser(t, adminToken, "bob", "user")
	bobToken := env.login(t, "bob", "password123")
	for _, route := range []struct {
		method string
		path   string
		body   any
	}{
		{http.MethodGet, "/api/admin/users", nil},
		{http.MethodGet, "/api/admin/storages", nil},
		{http.MethodPost, "/api/catalog/items", map[string]any{"id": "x", "title": "X"}},
	} {
		status, body := env.do(t, route.method, route.path, bobToken, route.body)
		if status != http.StatusForbidden {
			t.Errorf("%s %s as non-admin = %d, want 403 (body %s)", route.method, route.path, status, body)
		}
	}

	// Admin can list users and sees both accounts.
	status, body = env.do(t, http.MethodGet, "/api/admin/users", adminToken, nil)
	if status != http.StatusOK {
		t.Fatalf("list users status = %d", status)
	}
	if !strings.Contains(string(body), "bob") {
		t.Fatalf("list users missing bob: %s", body)
	}

	// Unauthenticated admin access is 401, not 403.
	status, _ = env.do(t, http.MethodGet, "/api/admin/users", "", nil)
	if status != http.StatusUnauthorized {
		t.Fatalf("unauth admin status = %d, want 401", status)
	}
}

func TestProgressLastWriteWinsAndIsolation(t *testing.T) {
	env := newTestEnv(t)
	adminToken := env.setupAdmin(t)
	env.createUser(t, adminToken, "alice", "user")
	env.createUser(t, adminToken, "bob", "user")

	alice := env.login(t, "alice", "password123")
	bob := env.login(t, "bob", "password123")

	postProgress := func(token string, payload any) map[string]any {
		t.Helper()
		status, body := env.do(t, http.MethodPost, "/api/progress", token, payload)
		if status != http.StatusOK {
			t.Fatalf("post progress status = %d, body = %s", status, body)
		}
		return decodeJSONMap(t, body)
	}

	getEntries := func(token string) map[string]any {
		t.Helper()
		status, body := env.do(t, http.MethodGet, "/api/progress", token, nil)
		if status != http.StatusOK {
			t.Fatalf("get progress status = %d, body = %s", status, body)
		}
		entries, ok := decodeJSONMap(t, body)["entries"].(map[string]any)
		if !ok {
			t.Fatalf("progress entries missing: %s", body)
		}
		return entries
	}

	// Newer write lands.
	res := postProgress(alice, map[string]any{
		"itemId": "m1", "positionSec": 10, "durationSec": 100,
		"completed": false, "updatedAt": "2026-12-11T10:00:00Z",
	})
	if res["applied"].(float64) != 1 {
		t.Fatalf("first write applied = %v, want 1", res["applied"])
	}

	// A stale write (older timestamp) must be ignored.
	res = postProgress(alice, map[string]any{
		"itemId": "m1", "positionSec": 999, "durationSec": 100,
		"completed": false, "updatedAt": "2026-12-11T09:00:00Z",
	})
	if res["applied"].(float64) != 0 {
		t.Fatalf("stale write applied = %v, want 0", res["applied"])
	}

	entries := getEntries(alice)
	entry := entries["m1"].(map[string]any)
	if entry["positionSec"].(float64) != 10 {
		t.Fatalf("stale write overwrote progress: %v", entry)
	}

	// A newer write replaces it.
	res = postProgress(alice, map[string]any{
		"itemId": "m1", "positionSec": 40, "durationSec": 100,
		"completed": false, "updatedAt": "2026-12-11T11:00:00Z",
	})
	if res["applied"].(float64) != 1 {
		t.Fatalf("newer write applied = %v, want 1", res["applied"])
	}

	// Batched writes are supported.
	res = postProgress(alice, []map[string]any{
		{"itemId": "m1", "positionSec": 41, "durationSec": 100, "completed": false, "updatedAt": "2026-12-11T12:00:00Z"},
		{"itemId": "m2", "positionSec": 5, "durationSec": 50, "completed": true, "updatedAt": "2026-12-11T12:30:00Z"},
	})
	if res["applied"].(float64) != 2 {
		t.Fatalf("batch applied = %v, want 2", res["applied"])
	}

	aliceEntries := getEntries(alice)
	if aliceEntries["m1"].(map[string]any)["positionSec"].(float64) != 41 {
		t.Fatalf("alice m1 = %v", aliceEntries["m1"])
	}

	// Bob writes his own progress for the same item and cannot see Alice's.
	postProgress(bob, map[string]any{
		"itemId": "m1", "positionSec": 7, "durationSec": 100,
		"completed": false, "updatedAt": "2026-12-11T10:30:00Z",
	})

	bobEntries := getEntries(bob)
	if bobEntries["m1"].(map[string]any)["positionSec"].(float64) != 7 {
		t.Fatalf("bob m1 = %v, want 7", bobEntries["m1"])
	}
	if _, leaked := bobEntries["m2"]; leaked {
		t.Fatalf("bob sees alice's m2 progress")
	}

	// Alice's state is untouched by Bob.
	aliceEntries = getEntries(alice)
	if aliceEntries["m1"].(map[string]any)["positionSec"].(float64) != 41 {
		t.Fatalf("alice progress changed after bob wrote: %v", aliceEntries["m1"])
	}
}

func TestStoragesNeverLeakSecretsAndPresignStreams(t *testing.T) {
	env := newTestEnv(t)
	adminToken := env.setupAdmin(t)

	status, body := env.do(t, http.MethodPost, "/api/admin/storages", adminToken, map[string]any{
		"name":      "garage",
		"endpoint":  "https://garage.example.com",
		"bucket":    "my-site-bucket",
		"region":    "garage",
		"accessKey": "AKIDEXAMPLE",
		"secretKey": "super-secret-key",
		"pathStyle": true,
	})
	if status != http.StatusOK {
		t.Fatalf("create storage status = %d, body = %s", status, body)
	}
	stored := decodeJSONMap(t, body)["storage"].(map[string]any)
	storageID, _ := stored["id"].(string)
	if storageID == "" {
		t.Fatalf("storage id missing: %s", body)
	}
	if strings.Contains(string(body), "super-secret-key") {
		t.Fatalf("create response leaked the secret key: %s", body)
	}

	// Listing storages must never include secret_key.
	status, body = env.do(t, http.MethodGet, "/api/admin/storages", adminToken, nil)
	if status != http.StatusOK {
		t.Fatalf("list storages status = %d", status)
	}
	if strings.Contains(string(body), "super-secret-key") || strings.Contains(string(body), "secretKey") {
		t.Fatalf("list storages leaked a secret: %s", body)
	}

	// Streaming mints a path-style presigned GET URL.
	status, body = env.do(t, http.MethodGet,
		"/api/stream-url?storageId="+storageID+"&key=media/movies/x.mkv", adminToken, nil)
	if status != http.StatusOK {
		t.Fatalf("stream-url status = %d, body = %s", status, body)
	}
	stream := decodeJSONMap(t, body)
	url, _ := stream["url"].(string)
	if !strings.Contains(url, "/my-site-bucket/media/movies/x.mkv") {
		t.Errorf("stream url is not path-style: %s", url)
	}
	if !strings.Contains(url, "X-Amz-Signature=") {
		t.Errorf("stream url is not signed: %s", url)
	}
	if stream["expiresIn"].(float64) != 3600 {
		t.Errorf("expiresIn = %v, want 3600", stream["expiresIn"])
	}

	// Upload presign is admin-only and requires the stream owner token here.
	status, body = env.do(t, http.MethodPost, "/api/uploads/presign", adminToken, map[string]any{
		"storageId":   storageID,
		"key":         "media/movies/y.mkv",
		"contentType": "video/x-matroska",
	})
	if status != http.StatusOK {
		t.Fatalf("upload presign status = %d, body = %s", status, body)
	}
	upload := decodeJSONMap(t, body)
	if !strings.Contains(upload["url"].(string), "X-Amz-SignedHeaders=content-type%3Bhost") &&
		!strings.Contains(upload["url"].(string), "X-Amz-SignedHeaders=content-type;host") {
		t.Errorf("upload presign did not sign content-type: %s", upload["url"])
	}
}
