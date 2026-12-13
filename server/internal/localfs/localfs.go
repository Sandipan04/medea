// Package localfs implements the "local" Medea storage driver: files are kept
// in plain folders on the server's own disk instead of an object store. It
// provides HMAC-signed, short-lived access tokens plus the small set of
// filesystem primitives the API layer needs (path resolution, recursive
// accounting and safe deletion).
//
// The package is intentionally dependency free so it can be exercised directly
// by unit tests without a database or HTTP server.
package localfs

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"time"
)

var (
	// ErrInvalidToken is returned when a token is malformed or its signature is
	// wrong.
	ErrInvalidToken = errors.New("localfs: invalid token")
	// ErrExpired is returned when a token is well-formed but past its expiry.
	ErrExpired = errors.New("localfs: token expired")
	// ErrUnsafePath is returned when a key would escape the storage root.
	ErrUnsafePath = errors.New("localfs: path escapes storage root")
)

// Token is the payload carried by a signed local stream/upload URL. It binds a
// storage node and object key to a single HTTP method and expiry.
type Token struct {
	StorageID string `json:"sid"`
	Key       string `json:"key"`
	Method    string `json:"m"`
	Exp       int64  `json:"exp"`
}

var b64 = base64.RawURLEncoding

// SignToken serializes and signs t with secret, producing a compact
// "<payload>.<signature>" string safe to place in a query parameter.
func SignToken(secret []byte, t Token) (string, error) {
	payload, err := json.Marshal(t)
	if err != nil {
		return "", fmt.Errorf("localfs: marshal token: %w", err)
	}
	encoded := b64.EncodeToString(payload)
	return encoded + "." + b64.EncodeToString(sign(secret, encoded)), nil
}

// VerifyToken validates signature and expiry. now is injectable for tests.
func VerifyToken(secret []byte, token string, now time.Time) (*Token, error) {
	token = strings.TrimSpace(token)
	parts := strings.Split(token, ".")
	if len(parts) != 2 {
		return nil, ErrInvalidToken
	}
	signature, err := b64.DecodeString(parts[1])
	if err != nil {
		return nil, ErrInvalidToken
	}
	if !hmac.Equal(signature, sign(secret, parts[0])) {
		return nil, ErrInvalidToken
	}
	payload, err := b64.DecodeString(parts[0])
	if err != nil {
		return nil, ErrInvalidToken
	}
	var t Token
	if err := json.Unmarshal(payload, &t); err != nil {
		return nil, ErrInvalidToken
	}
	if strings.TrimSpace(t.StorageID) == "" || strings.TrimSpace(t.Key) == "" {
		return nil, ErrInvalidToken
	}
	if t.Exp != 0 && now.UTC().Unix() >= t.Exp {
		return nil, ErrExpired
	}
	return &t, nil
}

func sign(secret []byte, encoded string) []byte {
	mac := hmac.New(sha256.New, secret)
	mac.Write([]byte(encoded))
	return mac.Sum(nil)
}

// Resolve joins key onto root and rejects any path that would escape root.
// Absolute keys are anchored at root and ".." segments are refused outright, so
// neither "../../etc/passwd" nor a Windows-style "..\\..\\secret" can break
// out of the storage directory.
func Resolve(root, key string) (string, error) {
	root = strings.TrimSpace(root)
	if root == "" {
		return "", ErrUnsafePath
	}
	key = strings.TrimSpace(key)
	if key == "" {
		return "", ErrUnsafePath
	}

	absRoot, err := filepath.Abs(root)
	if err != nil {
		return "", fmt.Errorf("localfs: resolve root: %w", err)
	}

	// Normalize separators and treat a leading slash as "inside root".
	normalized := strings.ReplaceAll(key, "\\", "/")
	normalized = strings.TrimPrefix(normalized, "/")
	cleanKey := filepath.Clean(normalized)
	if cleanKey == "." || cleanKey == "" {
		return "", ErrUnsafePath
	}
	if cleanKey == ".." || strings.HasPrefix(cleanKey, ".."+string(filepath.Separator)) {
		return "", ErrUnsafePath
	}

	full := filepath.Join(absRoot, cleanKey)
	if !within(absRoot, full) {
		return "", ErrUnsafePath
	}
	return full, nil
}

// within reports whether target is root itself or a descendant of it.
func within(root, target string) bool {
	rel, err := filepath.Rel(root, target)
	if err != nil {
		return false
	}
	if rel == "." {
		return true
	}
	return rel != ".." && !strings.HasPrefix(rel, ".."+string(filepath.Separator))
}

// DirSize returns the total size in bytes of every regular file under root.
// A missing root yields 0 rather than an error so a freshly created storage
// node reports empty usage.
func DirSize(root string) (int64, error) {
	root = strings.TrimSpace(root)
	if root == "" {
		return 0, nil
	}

	var total int64
	err := filepath.WalkDir(root, func(path string, d fs.DirEntry, walkErr error) error {
		if walkErr != nil {
			if errors.Is(walkErr, fs.ErrNotExist) {
				return nil
			}
			return walkErr
		}
		if d.IsDir() {
			return nil
		}
		info, err := d.Info()
		if err != nil {
			return err
		}
		total += info.Size()
		return nil
	})
	if err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			return 0, nil
		}
		return 0, err
	}
	return total, nil
}

// Delete removes the file named by key and then prunes any now-empty parent
// directories up to (but not including) root. Missing files are a no-op so
// catalog cleanup stays idempotent.
func Delete(root, key string) error {
	absRoot, err := filepath.Abs(strings.TrimSpace(root))
	if err != nil {
		return fmt.Errorf("localfs: resolve root: %w", err)
	}
	full, err := Resolve(root, key)
	if err != nil {
		return err
	}

	if err := os.Remove(full); err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			return nil
		}
		return err
	}

	for dir := filepath.Dir(full); dir != absRoot && within(absRoot, dir); dir = filepath.Dir(dir) {
		if err := os.Remove(dir); err != nil {
			break // non-empty or racing writer; stop pruning.
		}
	}
	return nil
}
