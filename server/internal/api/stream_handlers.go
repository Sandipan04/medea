package api

import (
	"net/http"
	"net/url"
	"strings"
	"time"

	"github.com/Sandipan04/medea/server/internal/azure"
	"github.com/Sandipan04/medea/server/internal/localfs"
	"github.com/Sandipan04/medea/server/internal/s3"
)

const presignExpirySeconds = 3600

// handleStreamURL mints a short-lived URL for an object so the client can stream
// it directly. For S3/Azure the bytes never touch the hub; for local disk the
// URL points back at this server's /api/local-stream endpoint.
func (s *Server) handleStreamURL(w http.ResponseWriter, r *http.Request) {
	query := r.URL.Query()
	storageID := strings.TrimSpace(query.Get("storageId"))
	key := strings.TrimSpace(query.Get("key"))
	if storageID == "" || key == "" {
		writeError(w, http.StatusBadRequest, "storageId and key are required")
		return
	}

	allowed, unrestricted, err := s.storageAccess(currentUser(r))
	if err != nil {
		writeError(w, http.StatusInternalServerError, "database unavailable")
		return
	}
	if !storageAllowed(allowed, unrestricted, storageID) {
		writeError(w, http.StatusForbidden, "storage access denied")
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

	streamURL, err := s.buildStreamURL(r, node, key)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "could not sign stream URL")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"url":       streamURL,
		"expiresIn": presignExpirySeconds,
	})
}

// buildStreamURL signs a GET URL appropriate to the storage node's driver.
func (s *Server) buildStreamURL(r *http.Request, node *s3.StorageNode, key string) (string, error) {
	switch normalizeStorageType(node.Type) {
	case storageTypeLocal:
		token, err := localfs.SignToken(s.localSecret(), localfs.Token{
			StorageID: node.ID,
			Key:       key,
			Method:    http.MethodGet,
			Exp:       time.Now().Add(time.Duration(presignExpirySeconds) * time.Second).Unix(),
		})
		if err != nil {
			return "", err
		}
		return externalBaseURL(r) + "/api/local-stream?token=" + url.QueryEscape(token), nil
	case storageTypeAzure:
		return azure.StreamURL(*node, key, presignExpirySeconds)
	default:
		return s3.PresignURL(http.MethodGet, *node, key, presignExpirySeconds)
	}
}

type uploadPresignRequest struct {
	StorageID   string `json:"storageId"`
	Key         string `json:"key"`
	ContentType string `json:"contentType"`
}

// handleUploadPresign mints a presigned PUT URL for admin uploads. When a
// contentType is supplied it becomes part of the S3 signature, so the uploader
// must send the same Content-Type header. Azure returns an extra header the
// client must send (x-ms-blob-type: BlockBlob); that map is echoed as "headers".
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

	response := map[string]any{
		"expiresIn":   presignExpirySeconds,
		"method":      http.MethodPut,
		"contentType": req.ContentType,
	}

	switch normalizeStorageType(node.Type) {
	case storageTypeLocal:
		token, err := localfs.SignToken(s.localSecret(), localfs.Token{
			StorageID: node.ID,
			Key:       req.Key,
			Method:    http.MethodPut,
			Exp:       time.Now().Add(time.Duration(presignExpirySeconds) * time.Second).Unix(),
		})
		if err != nil {
			writeError(w, http.StatusInternalServerError, "could not sign upload URL")
			return
		}
		response["url"] = externalBaseURL(r) + "/api/local-upload?token=" + url.QueryEscape(token)

	case storageTypeAzure:
		uploadURL, err := azure.UploadURL(*node, req.Key, presignExpirySeconds)
		if err != nil {
			writeError(w, http.StatusInternalServerError, "could not sign upload URL")
			return
		}
		response["url"] = uploadURL
		response["headers"] = map[string]string{"x-ms-blob-type": "BlockBlob"}

	default:
		var headers map[string]string
		if req.ContentType != "" {
			headers = map[string]string{"Content-Type": req.ContentType}
		}
		uploadURL, err := s3.PresignURLWithHeaders(http.MethodPut, *node, req.Key, presignExpirySeconds, headers)
		if err != nil {
			writeError(w, http.StatusInternalServerError, "could not sign upload URL")
			return
		}
		response["url"] = uploadURL
		if req.ContentType != "" {
			response["headers"] = map[string]string{"Content-Type": req.ContentType}
		}
	}

	writeJSON(w, http.StatusOK, response)
}
