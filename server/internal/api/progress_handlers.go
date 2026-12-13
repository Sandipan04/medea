package api

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"

	"github.com/Sandipan04/medea/server/internal/db"
)

// handleGetProgress returns only the caller's watch progress as a ProgressStore
// compatible payload.
func (s *Server) handleGetProgress(w http.ResponseWriter, r *http.Request) {
	user := currentUser(r)
	entries, err := s.DB.ListProgress(user.ID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "could not load progress")
		return
	}

	byID := make(map[string]db.Progress, len(entries))
	for _, entry := range entries {
		byID[entry.ItemID] = entry
	}

	writeJSON(w, http.StatusOK, map[string]any{
		"version": 1,
		"entries": byID,
	})
}

// handlePostProgress accepts a single progress object or a batch array and
// applies a Last-Write-Wins upsert per item. The user id always comes from the
// JWT, never the body, so one user cannot write another's progress.
func (s *Server) handlePostProgress(w http.ResponseWriter, r *http.Request) {
	user := currentUser(r)
	if user == nil {
		writeError(w, http.StatusUnauthorized, "not authenticated")
		return
	}

	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxBodyBytes))
	if err != nil {
		writeError(w, http.StatusBadRequest, "could not read request body")
		return
	}
	trimmed := bytes.TrimSpace(body)
	if len(trimmed) == 0 {
		writeError(w, http.StatusBadRequest, "request body is required")
		return
	}

	var entries []db.Progress
	if trimmed[0] == '[' {
		if err := json.Unmarshal(trimmed, &entries); err != nil {
			writeError(w, http.StatusBadRequest, "invalid progress array")
			return
		}
	} else {
		var single db.Progress
		if err := json.Unmarshal(trimmed, &single); err != nil {
			writeError(w, http.StatusBadRequest, "invalid progress object")
			return
		}
		entries = []db.Progress{single}
	}

	applied, err := s.DB.UpsertProgressBatch(user.ID, entries)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "could not save progress")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"applied": applied,
		"total":   len(entries),
	})
}
