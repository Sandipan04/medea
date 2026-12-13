package api

import (
	"errors"
	"io"
	"io/fs"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/Sandipan04/medea/server/internal/auth"
	"github.com/Sandipan04/medea/server/internal/localfs"
)

// Storage node type constants. Rows created by earlier releases only used "s3",
// so anything unrecognized keeps behaving as S3 for backward compatibility.
const (
	storageTypeLocal = "local"
	storageTypeAzure = "azure_blob"
	storageTypeS3    = "s3"
)

// normalizeStorageType maps the various spellings a client or CLI may send onto
// the three canonical driver names.
func normalizeStorageType(t string) string {
	switch strings.ToLower(strings.TrimSpace(t)) {
	case "local", "localfs", "disk", "local_disk":
		return storageTypeLocal
	case "azure", "azure_blob", "azureblob", "azure-blob", "blob":
		return storageTypeAzure
	default:
		return storageTypeS3
	}
}

// localSecret is the shared HMAC secret used to sign local stream/upload
// tokens. It reuses the JWT secret so no extra key material is introduced.
func (s *Server) localSecret() []byte { return s.JWT.Secret() }

// externalBaseURL reconstructs the public base URL of the hub from the incoming
// request, honoring the reverse proxy headers set by Caddy/Nginx/Cloudflare.
func externalBaseURL(r *http.Request) string {
	scheme := "http"
	if proto := firstForwarded(r.Header.Get("X-Forwarded-Proto")); proto != "" {
		scheme = proto
	} else if r.TLS != nil {
		scheme = "https"
	}
	host := firstForwarded(r.Header.Get("X-Forwarded-Host"))
	if host == "" {
		host = r.Host
	}
	return scheme + "://" + host
}

// firstForwarded returns the first value of a comma-separated forwarding header.
func firstForwarded(value string) string {
	if value == "" {
		return ""
	}
	if i := strings.IndexByte(value, ','); i >= 0 {
		value = value[:i]
	}
	return strings.TrimSpace(value)
}

// storageAccess resolves what a user is allowed to see. unrestricted=true means
// every storage node is visible: admins, and non-admins that have not opted into
// storage restriction. Otherwise the returned set is the allow-list.
func (s *Server) storageAccess(user *auth.User) (allowed map[string]struct{}, unrestricted bool, err error) {
	if user == nil {
		return nil, false, errors.New("api: no authenticated user")
	}
	if user.Role == "admin" {
		return nil, true, nil
	}
	dbUser, err := s.DB.GetUserByID(user.ID)
	if err != nil {
		return nil, false, err
	}
	if !dbUser.RestrictStorages {
		return nil, true, nil
	}
	ids, err := s.DB.UserStorageIDs(user.ID)
	if err != nil {
		return nil, false, err
	}
	allowed = make(map[string]struct{}, len(ids))
	for _, id := range ids {
		allowed[id] = struct{}{}
	}
	return allowed, false, nil
}

// storageAllowed reports whether storageID is visible under the given access.
func storageAllowed(allowed map[string]struct{}, unrestricted bool, storageID string) bool {
	if unrestricted {
		return true
	}
	_, ok := allowed[storageID]
	return ok
}

// handleLocalStream streams a file from a local disk storage node. The signed
// token (minted by /api/stream-url) binds the storage id, key, method and
// expiry. http.ServeContent provides full HTTP Range support for instant seeking
// without buffering the whole file.
func (s *Server) handleLocalStream(w http.ResponseWriter, r *http.Request) {
	token := strings.TrimSpace(r.URL.Query().Get("token"))
	if token == "" {
		writeError(w, http.StatusBadRequest, "token is required")
		return
	}
	tok, err := localfs.VerifyToken(s.localSecret(), token, time.Now())
	if err != nil {
		writeError(w, http.StatusForbidden, "invalid or expired token")
		return
	}
	if !strings.EqualFold(tok.Method, http.MethodGet) {
		writeError(w, http.StatusForbidden, "token is not valid for streaming")
		return
	}

	node, err := s.DB.GetStorage(tok.StorageID)
	if err != nil {
		if isNotFound(err) {
			writeError(w, http.StatusNotFound, "storage not found")
			return
		}
		writeError(w, http.StatusInternalServerError, "database unavailable")
		return
	}
	if normalizeStorageType(node.Type) != storageTypeLocal {
		writeError(w, http.StatusBadRequest, "storage is not a local disk node")
		return
	}

	full, err := localfs.Resolve(node.Endpoint, tok.Key)
	if err != nil {
		writeError(w, http.StatusBadRequest, "invalid object key")
		return
	}

	file, err := os.Open(full)
	if err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			writeError(w, http.StatusNotFound, "file not found")
			return
		}
		writeError(w, http.StatusInternalServerError, "could not open file")
		return
	}
	defer file.Close()

	info, err := file.Stat()
	if err != nil {
		writeError(w, http.StatusInternalServerError, "could not stat file")
		return
	}
	if info.IsDir() {
		writeError(w, http.StatusNotFound, "file not found")
		return
	}
	http.ServeContent(w, r, info.Name(), info.ModTime(), file)
}

// handleLocalUpload streams a request body straight to disk for a local storage
// node. The signed token (minted by /api/uploads/presign) authorizes a single
// PUT. Parent directories are created and the optional max_storage_bytes quota
// is enforced before committing the file.
func (s *Server) handleLocalUpload(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPut {
		w.Header().Set("Allow", http.MethodPut)
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}

	token := strings.TrimSpace(r.URL.Query().Get("token"))
	if token == "" {
		writeError(w, http.StatusBadRequest, "token is required")
		return
	}
	tok, err := localfs.VerifyToken(s.localSecret(), token, time.Now())
	if err != nil {
		writeError(w, http.StatusForbidden, "invalid or expired token")
		return
	}
	if !strings.EqualFold(tok.Method, http.MethodPut) {
		writeError(w, http.StatusForbidden, "token is not valid for upload")
		return
	}

	node, err := s.DB.GetStorage(tok.StorageID)
	if err != nil {
		if isNotFound(err) {
			writeError(w, http.StatusNotFound, "storage not found")
			return
		}
		writeError(w, http.StatusInternalServerError, "database unavailable")
		return
	}
	if normalizeStorageType(node.Type) != storageTypeLocal {
		writeError(w, http.StatusBadRequest, "storage is not a local disk node")
		return
	}

	full, err := localfs.Resolve(node.Endpoint, tok.Key)
	if err != nil {
		writeError(w, http.StatusBadRequest, "invalid object key")
		return
	}
	if err := os.MkdirAll(filepath.Dir(full), 0o750); err != nil {
		writeError(w, http.StatusInternalServerError, "could not create directory")
		return
	}

	// remaining < 0 means unlimited; otherwise it is the number of bytes the
	// upload may still write before hitting the node quota.
	remaining := int64(-1)
	if node.MaxStorageBytes != nil && *node.MaxStorageBytes > 0 {
		current, err := localfs.DirSize(node.Endpoint)
		if err != nil {
			writeError(w, http.StatusInternalServerError, "could not compute storage usage")
			return
		}
		remaining = *node.MaxStorageBytes - current
		if remaining < 0 {
			remaining = 0
		}
		if r.ContentLength > remaining {
			writeError(w, http.StatusInsufficientStorage, "storage quota exceeded")
			return
		}
	}

	file, err := os.OpenFile(full, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o640)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "could not create file")
		return
	}

	var reader io.Reader = r.Body
	if remaining >= 0 {
		reader = io.LimitReader(r.Body, remaining+1)
	}
	written, copyErr := io.Copy(file, reader)
	closeErr := file.Close()

	if copyErr != nil {
		_ = os.Remove(full)
		writeError(w, http.StatusInternalServerError, "could not write file")
		return
	}
	if remaining >= 0 && written > remaining {
		_ = os.Remove(full)
		writeError(w, http.StatusInsufficientStorage, "storage quota exceeded")
		return
	}
	if closeErr != nil {
		_ = os.Remove(full)
		writeError(w, http.StatusInternalServerError, "could not finalize file")
		return
	}

	writeJSON(w, http.StatusCreated, map[string]any{
		"ok":        true,
		"key":       tok.Key,
		"sizeBytes": written,
	})
}
