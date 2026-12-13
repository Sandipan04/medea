package api

import (
	"net/http"
	"strings"

	"github.com/Sandipan04/medea/server/internal/s3"
)

const presignExpirySeconds = 3600

// handleStreamURL mints a short-lived presigned GET URL for an object so the
// client can stream straight from the object store. Video bytes never touch the
// hub server.
func (s *Server) handleStreamURL(w http.ResponseWriter, r *http.Request) {
	query := r.URL.Query()
	storageID := strings.TrimSpace(query.Get("storageId"))
	key := strings.TrimSpace(query.Get("key"))
	if storageID == "" || key == "" {
		writeError(w, http.StatusBadRequest, "storageId and key are required")
		return
	}

	node, err := s.DB.GetStorage(storageID)
	if err != nil {
		if isNotFound(err) {
			writeError(w, http.StatusNotFound, "storage not found")
			return
		}
		writeError(w, http.StatusInternalServerError, "database unavailable")
		return
	}

	url, err := s3.PresignURL(http.MethodGet, *node, key, presignExpirySeconds)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "could not presign stream URL")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"url":       url,
		"expiresIn": presignExpirySeconds,
	})
}

type uploadPresignRequest struct {
	StorageID   string `json:"storageId"`
	Key         string `json:"key"`
	ContentType string `json:"contentType"`
}

// handleUploadPresign mints a presigned PUT URL for admin uploads. When a
// contentType is supplied it becomes part of the signature, so the uploader
// must send the same Content-Type header.
func (s *Server) handleUploadPresign(w http.ResponseWriter, r *http.Request) {
	var req uploadPresignRequest
	if err := decodeJSONLoose(w, r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	req.StorageID = strings.TrimSpace(req.StorageID)
	req.Key = strings.TrimSpace(req.Key)
	req.ContentType = strings.TrimSpace(req.ContentType)
	if req.StorageID == "" || req.Key == "" {
		writeError(w, http.StatusBadRequest, "storageId and key are required")
		return
	}

	node, err := s.DB.GetStorage(req.StorageID)
	if err != nil {
		if isNotFound(err) {
			writeError(w, http.StatusNotFound, "storage not found")
			return
		}
		writeError(w, http.StatusInternalServerError, "database unavailable")
		return
	}

	var headers map[string]string
	if req.ContentType != "" {
		headers = map[string]string{"Content-Type": req.ContentType}
	}

	url, err := s3.PresignURLWithHeaders(http.MethodPut, *node, req.Key, presignExpirySeconds, headers)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "could not presign upload URL")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"url":         url,
		"expiresIn":   presignExpirySeconds,
		"method":      http.MethodPut,
		"contentType": req.ContentType,
	})
}
