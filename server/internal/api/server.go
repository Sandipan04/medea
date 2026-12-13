// Package api wires the HTTP surface: authentication, admin management,
// catalog, progress sync, presigned streaming and metadata proxying.
package api

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"time"

	"github.com/Sandipan04/medea/server/internal/auth"
	"github.com/Sandipan04/medea/server/internal/db"
	"github.com/Sandipan04/medea/server/internal/s3"
)

const maxBodyBytes = 8 << 20 // 8 MiB; catalog upserts can be sizeable.

// Server holds the dependencies shared by every handler.
type Server struct {
	DB        *db.DB
	JWT       *auth.Manager
	TMDBToken string
	HTTP      *http.Client

	// DeleteObjects removes the given keys from a storage node. It defaults to
	// the real S3 implementation and is overridden in tests to record calls.
	DeleteObjects func(node s3.StorageNode, keys []string) error
}

// NewServer builds a Server. A nil client gets a sane default.
func NewServer(database *db.DB, jwt *auth.Manager, tmdbToken string, client *http.Client) *Server {
	if client == nil {
		client = &http.Client{Timeout: 15 * time.Second}
	}
	return &Server{
		DB:            database,
		JWT:           jwt,
		TMDBToken:     strings.TrimSpace(tmdbToken),
		HTTP:          client,
		DeleteObjects: s3.DeleteObjects,
	}
}

// Handler returns the fully routed HTTP handler.
func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()

	// Public.
	mux.HandleFunc("GET /api/health", s.handleHealth)
	mux.HandleFunc("POST /api/auth/setup", s.handleSetup)
	mux.HandleFunc("POST /api/auth/login", s.handleLogin)

	// Local disk storage driver: signed, short-lived stream and upload endpoints.
	mux.HandleFunc("GET /api/local-stream", s.handleLocalStream)
	mux.HandleFunc("PUT /api/local-upload", s.handleLocalUpload)

	// Authenticated.
	mux.Handle("GET /api/auth/me", s.authed(http.HandlerFunc(s.handleMe)))
	mux.Handle("GET /api/catalog", s.authed(http.HandlerFunc(s.handleCatalog)))
	mux.Handle("GET /api/progress", s.authed(http.HandlerFunc(s.handleGetProgress)))
	mux.Handle("POST /api/progress", s.authed(http.HandlerFunc(s.handlePostProgress)))
	mux.Handle("GET /api/stream-url", s.authed(http.HandlerFunc(s.handleStreamURL)))
	mux.Handle("GET /api/metadata/search", s.authed(http.HandlerFunc(s.handleMetadataSearch)))
	mux.Handle("GET /api/storages/stats", s.authed(http.HandlerFunc(s.handleStorageStats)))

	// Admin only.
	mux.Handle("GET /api/admin/users", s.admin(http.HandlerFunc(s.handleListUsers)))
	mux.Handle("POST /api/admin/users", s.admin(http.HandlerFunc(s.handleCreateUser)))
	mux.Handle("DELETE /api/admin/users", s.admin(http.HandlerFunc(s.handleDeleteUser)))
	mux.Handle("PUT /api/admin/users/{id}/storages", s.admin(http.HandlerFunc(s.handleUpdateUserStorageAccess)))
	mux.Handle("GET /api/admin/storages", s.admin(http.HandlerFunc(s.handleListStorages)))
	mux.Handle("POST /api/admin/storages", s.admin(http.HandlerFunc(s.handleUpsertStorage)))
	mux.Handle("DELETE /api/admin/storages", s.admin(http.HandlerFunc(s.handleDeleteStorage)))
	mux.Handle("POST /api/catalog/items", s.admin(http.HandlerFunc(s.handleUpsertItem)))
	mux.Handle("DELETE /api/catalog/items/{id}", s.admin(http.HandlerFunc(s.handleDeleteItem)))
	mux.Handle("DELETE /api/catalog/episodes/{id}", s.admin(http.HandlerFunc(s.handleDeleteEpisode)))
	mux.Handle("POST /api/uploads/presign", s.admin(http.HandlerFunc(s.handleUploadPresign)))

	return mux
}

func (s *Server) authed(next http.Handler) http.Handler {
	return s.JWT.RequireAuth(next)
}

func (s *Server) admin(next http.Handler) http.Handler {
	return s.JWT.RequireAuth(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		user, ok := auth.UserFromContext(r.Context())
		if !ok || user.Role != "admin" {
			writeError(w, http.StatusForbidden, "admin role required")
			return
		}
		next.ServeHTTP(w, r)
	}))
}

// currentUser returns the authenticated principal. It is only called from
// handlers mounted behind RequireAuth.
func currentUser(r *http.Request) *auth.User {
	user, _ := auth.UserFromContext(r.Context())
	return user
}

// --- JSON helpers -----------------------------------------------------------

func writeJSON(w http.ResponseWriter, status int, payload any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	if payload != nil {
		_ = json.NewEncoder(w).Encode(payload)
	}
}

func writeError(w http.ResponseWriter, status int, message string) {
	writeJSON(w, status, map[string]string{"error": message})
}

func decodeJSON(w http.ResponseWriter, r *http.Request, dst any) error {
	r.Body = http.MaxBytesReader(w, r.Body, maxBodyBytes)
	decoder := json.NewDecoder(r.Body)
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(dst); err != nil {
		return fmt.Errorf("invalid JSON body: %w", err)
	}
	return nil
}

// decodeJSONLoose is like decodeJSON but tolerates unknown fields, which keeps
// the catalog upsert forward-compatible with richer client payloads.
func decodeJSONLoose(w http.ResponseWriter, r *http.Request, dst any) error {
	r.Body = http.MaxBytesReader(w, r.Body, maxBodyBytes)
	decoder := json.NewDecoder(r.Body)
	if err := decoder.Decode(dst); err != nil {
		return fmt.Errorf("invalid JSON body: %w", err)
	}
	return nil
}

func isNotFound(err error) bool {
	return errors.Is(err, db.ErrNotFound)
}

func readAllLimited(r io.Reader, limit int64) ([]byte, error) {
	return io.ReadAll(io.LimitReader(r, limit))
}
