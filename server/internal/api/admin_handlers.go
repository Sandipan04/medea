package api

import (
	"encoding/json"
	"net/http"
	"strings"

	"github.com/Sandipan04/medea/server/internal/auth"
	"github.com/Sandipan04/medea/server/internal/db"
	"github.com/Sandipan04/medea/server/internal/s3"
)

type createUserRequest struct {
	Username string `json:"username"`
	Password string `json:"password"`
	Role     string `json:"role"`
}

// handleListUsers returns every account (never password hashes).
func (s *Server) handleListUsers(w http.ResponseWriter, r *http.Request) {
	users, err := s.DB.ListUsers()
	if err != nil {
		writeError(w, http.StatusInternalServerError, "could not list users")
		return
	}
	out := make([]userResponse, 0, len(users))
	for _, u := range users {
		out = append(out, toUserResponse(u))
	}
	writeJSON(w, http.StatusOK, map[string]any{"users": out})
}

// handleCreateUser adds a user. Roles are admin or user (default user).
func (s *Server) handleCreateUser(w http.ResponseWriter, r *http.Request) {
	var req createUserRequest
	if err := decodeJSON(w, r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if msg := validateCredentials(credentials{Username: req.Username, Password: req.Password}); msg != "" {
		writeError(w, http.StatusBadRequest, msg)
		return
	}

	role := strings.TrimSpace(req.Role)
	if role == "" {
		role = "user"
	}
	if role != "admin" && role != "user" {
		writeError(w, http.StatusBadRequest, "role must be 'admin' or 'user'")
		return
	}

	username := strings.TrimSpace(req.Username)
	if _, err := s.DB.GetUserByUsername(username); err == nil {
		writeError(w, http.StatusConflict, "username already exists")
		return
	} else if !isNotFound(err) {
		writeError(w, http.StatusInternalServerError, "database unavailable")
		return
	}

	hash, err := auth.HashPassword(req.Password)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "could not hash password")
		return
	}
	user := db.User{
		ID:           db.NewID(),
		Username:     username,
		PasswordHash: hash,
		Role:         role,
		CreatedAt:    db.NowISO(),
	}
	if err := s.DB.CreateUser(user); err != nil {
		writeError(w, http.StatusInternalServerError, "could not create user")
		return
	}
	writeJSON(w, http.StatusCreated, toUserResponse(user))
}

// handleDeleteUser removes a user, protecting the final admin account.
func (s *Server) handleDeleteUser(w http.ResponseWriter, r *http.Request) {
	id, ok := resourceID(w, r)
	if !ok {
		writeError(w, http.StatusBadRequest, "user id is required")
		return
	}

	target, err := s.DB.GetUserByID(id)
	if err != nil {
		if isNotFound(err) {
			writeError(w, http.StatusNotFound, "user not found")
			return
		}
		writeError(w, http.StatusInternalServerError, "database unavailable")
		return
	}

	if target.Role == "admin" {
		admins, err := s.DB.CountAdmins()
		if err != nil {
			writeError(w, http.StatusInternalServerError, "database unavailable")
			return
		}
		if admins <= 1 {
			writeError(w, http.StatusConflict, "cannot delete the last admin")
			return
		}
	}

	deleted, err := s.DB.DeleteUser(id)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "could not delete user")
		return
	}
	if !deleted {
		writeError(w, http.StatusNotFound, "user not found")
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

type storageInput struct {
	ID              string `json:"id"`
	Name            string `json:"name"`
	Type            string `json:"type"`
	Endpoint        string `json:"endpoint"`
	Bucket          string `json:"bucket"`
	Region          string `json:"region"`
	AccessKey       string `json:"accessKey"`
	SecretKey       string `json:"secretKey"`
	PathStyle       *bool  `json:"pathStyle"`
	MaxStorageBytes *int64 `json:"maxStorageBytes"`
}

// handleListStorages returns registered storage nodes with secrets stripped.
func (s *Server) handleListStorages(w http.ResponseWriter, r *http.Request) {
	nodes, err := s.DB.ListStorages()
	if err != nil {
		writeError(w, http.StatusInternalServerError, "could not list storages")
		return
	}
	for i := range nodes {
		nodes[i].SecretKey = ""
	}
	writeJSON(w, http.StatusOK, map[string]any{"storages": nodes})
}

// handleUpsertStorage creates or updates a storage node.
func (s *Server) handleUpsertStorage(w http.ResponseWriter, r *http.Request) {
	var in storageInput
	if err := decodeJSONLoose(w, r, &in); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}

	in.Endpoint = strings.TrimSpace(in.Endpoint)
	in.Bucket = strings.TrimSpace(in.Bucket)
	in.AccessKey = strings.TrimSpace(in.AccessKey)
	if in.Endpoint == "" || in.Bucket == "" || in.AccessKey == "" {
		writeError(w, http.StatusBadRequest, "endpoint, bucket and accessKey are required")
		return
	}

	node := s3.StorageNode{
		ID:        strings.TrimSpace(in.ID),
		Name:      strings.TrimSpace(in.Name),
		Type:      strings.TrimSpace(in.Type),
		Endpoint:  in.Endpoint,
		Bucket:    in.Bucket,
		Region:    strings.TrimSpace(in.Region),
		AccessKey: in.AccessKey,
		SecretKey: in.SecretKey,
	}
	if in.MaxStorageBytes != nil && *in.MaxStorageBytes > 0 {
		node.MaxStorageBytes = in.MaxStorageBytes
	}
	if node.Name == "" {
		node.Name = node.Bucket
	}
	if node.Type == "" {
		node.Type = "s3"
	}
	if node.Region == "" {
		node.Region = "garage"
	}
	node.PathStyle = true
	if in.PathStyle != nil {
		node.PathStyle = *in.PathStyle
	}

	if node.ID == "" {
		node.ID = db.NewID()
		node.CreatedAt = db.NowISO()
	} else if existing, err := s.DB.GetStorage(node.ID); err == nil {
		node.CreatedAt = existing.CreatedAt
		// Preserve the stored secret when an update omits it.
		if node.SecretKey == "" {
			node.SecretKey = existing.SecretKey
		}
		// An omitted quota keeps the previously stored limit; clients send an
		// explicit positive value to set one, or omit the field to preserve it.
		if node.MaxStorageBytes == nil {
			node.MaxStorageBytes = existing.MaxStorageBytes
		}
	} else if !isNotFound(err) {
		writeError(w, http.StatusInternalServerError, "database unavailable")
		return
	}
	if node.SecretKey == "" {
		writeError(w, http.StatusBadRequest, "secretKey is required")
		return
	}

	if err := s.DB.UpsertStorage(node); err != nil {
		writeError(w, http.StatusInternalServerError, "could not save storage")
		return
	}
	node.SecretKey = ""
	writeJSON(w, http.StatusOK, map[string]any{"storage": node})
}

// handleDeleteStorage removes a storage node.
func (s *Server) handleDeleteStorage(w http.ResponseWriter, r *http.Request) {
	id, ok := resourceID(w, r)
	if !ok {
		writeError(w, http.StatusBadRequest, "storage id is required")
		return
	}
	deleted, err := s.DB.DeleteStorage(id)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "could not delete storage")
		return
	}
	if !deleted {
		writeError(w, http.StatusNotFound, "storage not found")
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// resourceID resolves an id from the query string, falling back to a JSON body
// of the form {"id": "..."}. DELETE requests may carry no body at all.
func resourceID(w http.ResponseWriter, r *http.Request) (string, bool) {
	if id := strings.TrimSpace(r.URL.Query().Get("id")); id != "" {
		return id, true
	}
	if r.Body == nil {
		return "", false
	}
	r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
	var body struct {
		ID string `json:"id"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		return "", false
	}
	id := strings.TrimSpace(body.ID)
	return id, id != ""
}
