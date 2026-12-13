package api

import (
	"net/http"
	"strings"

	"github.com/Sandipan04/medea/server/internal/auth"
	"github.com/Sandipan04/medea/server/internal/db"
)

type credentials struct {
	Username string `json:"username"`
	Password string `json:"password"`
}

type userResponse struct {
	ID        string `json:"id"`
	Username  string `json:"username"`
	Role      string `json:"role"`
	CreatedAt string `json:"createdAt,omitempty"`
	// RestrictStorages reports whether a non-admin account is scoped to a
	// subset of storage nodes. StorageIDs is the allow-list, omitted for
	// admins and unrestricted users.
	RestrictStorages bool     `json:"restrictStorages"`
	StorageIDs       []string `json:"storageIds,omitempty"`
}

func toUserResponse(u db.User) userResponse {
	return userResponse{
		ID:               u.ID,
		Username:         u.Username,
		Role:             u.Role,
		CreatedAt:        u.CreatedAt,
		RestrictStorages: u.RestrictStorages,
	}
}

func validateCredentials(c credentials) string {
	if strings.TrimSpace(c.Username) == "" {
		return "username is required"
	}
	if len(c.Password) < 6 {
		return "password must be at least 6 characters"
	}
	return ""
}

func (s *Server) handleHealth(w http.ResponseWriter, r *http.Request) {
	count, err := s.DB.CountUsers()
	if err != nil {
		writeError(w, http.StatusInternalServerError, "database unavailable")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"status":     "ok",
		"needsSetup": count == 0,
	})
}

// handleSetup creates the first admin account. It refuses to run once any user
// exists, so it cannot be used to mint extra admins.
func (s *Server) handleSetup(w http.ResponseWriter, r *http.Request) {
	var creds credentials
	if err := decodeJSON(w, r, &creds); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if msg := validateCredentials(creds); msg != "" {
		writeError(w, http.StatusBadRequest, msg)
		return
	}

	count, err := s.DB.CountUsers()
	if err != nil {
		writeError(w, http.StatusInternalServerError, "database unavailable")
		return
	}
	if count > 0 {
		writeError(w, http.StatusConflict, "setup has already been completed")
		return
	}

	hash, err := auth.HashPassword(creds.Password)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "could not hash password")
		return
	}

	user := db.User{
		ID:           db.NewID(),
		Username:     strings.TrimSpace(creds.Username),
		PasswordHash: hash,
		Role:         "admin",
		CreatedAt:    db.NowISO(),
	}
	if err := s.DB.CreateUser(user); err != nil {
		writeError(w, http.StatusInternalServerError, "could not create admin user")
		return
	}
	writeJSON(w, http.StatusCreated, toUserResponse(user))
}

// handleLogin verifies credentials and issues a JWT.
func (s *Server) handleLogin(w http.ResponseWriter, r *http.Request) {
	var creds credentials
	if err := decodeJSON(w, r, &creds); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}

	user, err := s.DB.GetUserByUsername(strings.TrimSpace(creds.Username))
	if err != nil {
		// A missing user and a wrong password are indistinguishable on purpose.
		writeError(w, http.StatusUnauthorized, "invalid username or password")
		return
	}
	if !auth.CheckPassword(user.PasswordHash, creds.Password) {
		writeError(w, http.StatusUnauthorized, "invalid username or password")
		return
	}

	token, err := s.JWT.Sign(auth.Claims{
		Sub:      user.ID,
		Username: user.Username,
		Role:     user.Role,
	})
	if err != nil {
		writeError(w, http.StatusInternalServerError, "could not issue token")
		return
	}

	writeJSON(w, http.StatusOK, map[string]any{
		"token": token,
		"user":  toUserResponse(*user),
	})
}

// handleMe returns the caller's identity, re-checked against the database so a
// deleted account cannot keep using a live token.
func (s *Server) handleMe(w http.ResponseWriter, r *http.Request) {
	principal := currentUser(r)
	if principal == nil {
		writeError(w, http.StatusUnauthorized, "not authenticated")
		return
	}
	user, err := s.DB.GetUserByID(principal.ID)
	if err != nil {
		if isNotFound(err) {
			writeError(w, http.StatusUnauthorized, "account no longer exists")
			return
		}
		writeError(w, http.StatusInternalServerError, "database unavailable")
		return
	}
	writeJSON(w, http.StatusOK, toUserResponse(*user))
}
