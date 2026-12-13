package api_test

import (
	"bytes"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// doRaw performs a request against an absolute URL with an optional raw body and
// extra headers, returning the status, headers and body. It is used to hit the
// signed local-stream/local-upload endpoints exactly as a client would.
func (e *testEnv) doRaw(t *testing.T, method, rawURL string, body []byte, headers map[string]string) (int, http.Header, []byte) {
	t.Helper()
	var reader io.Reader
	if body != nil {
		reader = bytes.NewReader(body)
	}
	req, err := http.NewRequest(method, rawURL, reader)
	if err != nil {
		t.Fatalf("new raw request: %v", err)
	}
	for name, value := range headers {
		req.Header.Set(name, value)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("do raw request: %v", err)
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatalf("read raw body: %v", err)
	}
	return resp.StatusCode, resp.Header, data
}

// createLocalStorage registers a local disk node rooted at root and returns its
// id. maxBytes, when non-nil, sets the node quota.
func createLocalStorage(t *testing.T, env *testEnv, adminToken, root string, maxBytes *int64) string {
	t.Helper()
	body := map[string]any{"name": "local", "type": "local", "endpoint": root}
	if maxBytes != nil {
		body["maxStorageBytes"] = *maxBytes
	}
	status, resp := env.do(t, http.MethodPost, "/api/admin/storages", adminToken, body)
	if status != http.StatusOK {
		t.Fatalf("create local storage status = %d, body = %s", status, resp)
	}
	stored := decodeJSONMap(t, resp)["storage"].(map[string]any)
	id, _ := stored["id"].(string)
	if id == "" {
		t.Fatalf("local storage id missing: %s", resp)
	}
	if stored["type"] != "local" {
		t.Fatalf("stored type = %v, want local", stored["type"])
	}
	return id
}

// createAzureStorage registers an azure_blob node and returns its id.
func createAzureStorage(t *testing.T, env *testEnv, adminToken string) string {
	t.Helper()
	status, resp := env.do(t, http.MethodPost, "/api/admin/storages", adminToken, map[string]any{
		"name":      "azure",
		"type":      "azure_blob",
		"endpoint":  "https://myaccount.blob.core.windows.net",
		"bucket":    "media",
		"accessKey": "myaccount",
		"secretKey": "dGhpcy1pcy1hLWtleQ==",
	})
	if status != http.StatusOK {
		t.Fatalf("create azure storage status = %d, body = %s", status, resp)
	}
	if strings.Contains(string(resp), "dGhpcy1pcy1hLWtleQ==") {
		t.Fatalf("azure create response leaked the account key: %s", resp)
	}
	stored := decodeJSONMap(t, resp)["storage"].(map[string]any)
	id, _ := stored["id"].(string)
	if id == "" {
		t.Fatalf("azure storage id missing: %s", resp)
	}
	return id
}

// userIDByName resolves a user's id from the admin list endpoint.
func userIDByName(t *testing.T, env *testEnv, adminToken, username string) string {
	t.Helper()
	status, resp := env.do(t, http.MethodGet, "/api/admin/users", adminToken, nil)
	if status != http.StatusOK {
		t.Fatalf("list users status = %d", status)
	}
	users, _ := decodeJSONMap(t, resp)["users"].([]any)
	for _, raw := range users {
		user, _ := raw.(map[string]any)
		if user["username"] == username {
			id, _ := user["id"].(string)
			return id
		}
	}
	t.Fatalf("user %q not found: %s", username, resp)
	return ""
}

// presignLocalUpload mints a signed local upload URL for the given key.
func presignLocalUpload(t *testing.T, env *testEnv, adminToken, storageID, key string) string {
	t.Helper()
	status, body := env.do(t, http.MethodPost, "/api/uploads/presign", adminToken, map[string]any{
		"storageId":   storageID,
		"key":         key,
		"contentType": "video/x-matroska",
	})
	if status != http.StatusOK {
		t.Fatalf("presign upload %q status = %d, body = %s", key, status, body)
	}
	uploadURL, _ := decodeJSONMap(t, body)["url"].(string)
	if !strings.Contains(uploadURL, "/api/local-upload?token=") {
		t.Fatalf("local upload url = %s", uploadURL)
	}
	return uploadURL
}

func TestLocalStorageSignedStreamSupportsRange(t *testing.T) {
	env := newTestEnv(t)
	adminToken := env.setupAdmin(t)
	root := t.TempDir()
	storageID := createLocalStorage(t, env, adminToken, root, nil)

	content := []byte("0123456789ABCDEF")
	key := "movies/Film/file.mkv"
	filePath := filepath.Join(root, "movies", "Film", "file.mkv")
	if err := os.MkdirAll(filepath.Dir(filePath), 0o750); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	if err := os.WriteFile(filePath, content, 0o600); err != nil {
		t.Fatalf("write: %v", err)
	}

	status, body := env.do(t, http.MethodGet,
		"/api/stream-url?storageId="+storageID+"&key="+key, adminToken, nil)
	if status != http.StatusOK {
		t.Fatalf("stream-url status = %d, body = %s", status, body)
	}
	streamURL, _ := decodeJSONMap(t, body)["url"].(string)
	if !strings.Contains(streamURL, "/api/local-stream?token=") {
		t.Fatalf("stream url = %s", streamURL)
	}

	// Full GET serves the whole file and advertises range support.
	status, headers, got := env.doRaw(t, http.MethodGet, streamURL, nil, nil)
	if status != http.StatusOK {
		t.Fatalf("full GET status = %d", status)
	}
	if !bytes.Equal(got, content) {
		t.Fatalf("full body = %q, want %q", got, content)
	}
	if headers.Get("Accept-Ranges") != "bytes" {
		t.Errorf("Accept-Ranges = %q, want bytes", headers.Get("Accept-Ranges"))
	}

	// Range request returns 206 with the requested slice.
	status, headers, got = env.doRaw(t, http.MethodGet, streamURL, nil, map[string]string{"Range": "bytes=4-7"})
	if status != http.StatusPartialContent {
		t.Fatalf("range status = %d, want 206", status)
	}
	if string(got) != "4567" {
		t.Fatalf("range body = %q, want 4567", got)
	}
	if !strings.HasPrefix(headers.Get("Content-Range"), "bytes 4-7/") {
		t.Errorf("Content-Range = %q", headers.Get("Content-Range"))
	}

	// A missing key yields 404.
	status, body = env.do(t, http.MethodGet,
		"/api/stream-url?storageId="+storageID+"&key=movies/Film/missing.mkv", adminToken, nil)
	if status != http.StatusOK {
		t.Fatalf("stream-url missing status = %d", status)
	}
	missingURL, _ := decodeJSONMap(t, body)["url"].(string)
	status, _, _ = env.doRaw(t, http.MethodGet, missingURL, nil, nil)
	if status != http.StatusNotFound {
		t.Fatalf("missing file status = %d, want 404", status)
	}
}

func TestLocalStorageSignedUploadQuotaAndTraversal(t *testing.T) {
	env := newTestEnv(t)
	adminToken := env.setupAdmin(t)
	root := t.TempDir()
	limit := int64(100)
	storageID := createLocalStorage(t, env, adminToken, root, &limit)

	chunk := bytes.Repeat([]byte("a"), 40)

	// First upload creates parent folders and the file.
	status, _, _ := env.doRaw(t, http.MethodPut,
		presignLocalUpload(t, env, adminToken, storageID, "movies/A/one.mkv"),
		chunk, map[string]string{"Content-Type": "video/x-matroska"})
	if status != http.StatusCreated {
		t.Fatalf("upload1 status = %d, want 201", status)
	}
	if _, err := os.Stat(filepath.Join(root, "movies", "A", "one.mkv")); err != nil {
		t.Fatalf("uploaded file missing: %v", err)
	}

	// Second upload brings total usage to 80 bytes.
	status, _, _ = env.doRaw(t, http.MethodPut,
		presignLocalUpload(t, env, adminToken, storageID, "movies/B/two.mkv"),
		chunk, nil)
	if status != http.StatusCreated {
		t.Fatalf("upload2 status = %d, want 201", status)
	}

	// Third upload would exceed the 100-byte quota and must be rejected.
	status, _, _ = env.doRaw(t, http.MethodPut,
		presignLocalUpload(t, env, adminToken, storageID, "movies/C/three.mkv"),
		chunk, nil)
	if status != http.StatusInsufficientStorage {
		t.Fatalf("over-quota status = %d, want 507", status)
	}
	if _, err := os.Stat(filepath.Join(root, "movies", "C", "three.mkv")); !os.IsNotExist(err) {
		t.Fatalf("over-quota file leaked to disk: %v", err)
	}

	// A traversal key is refused and never escapes the root.
	status, _, _ = env.doRaw(t, http.MethodPut,
		presignLocalUpload(t, env, adminToken, storageID, "../../escape.mkv"),
		chunk, nil)
	if status != http.StatusBadRequest {
		t.Fatalf("traversal upload status = %d, want 400", status)
	}
	if _, err := os.Stat(filepath.Join(filepath.Dir(root), "escape.mkv")); !os.IsNotExist(err) {
		t.Fatalf("traversal escaped the storage root")
	}
}

func TestLocalDeleteItemRemovesDiskFile(t *testing.T) {
	env := newTestEnv(t)
	adminToken := env.setupAdmin(t)
	root := t.TempDir()
	storageID := createLocalStorage(t, env, adminToken, root, nil)

	key := "movies/Film/file.mkv"
	filePath := filepath.Join(root, "movies", "Film", "file.mkv")
	if err := os.MkdirAll(filepath.Dir(filePath), 0o750); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	if err := os.WriteFile(filePath, []byte("data"), 0o600); err != nil {
		t.Fatalf("write: %v", err)
	}

	status, body := env.do(t, http.MethodPost, "/api/catalog/items", adminToken, map[string]any{
		"id": "movie-local", "libraryId": "movies", "type": "movie", "title": "Film",
		"storageId": storageID, "storageKey": key,
	})
	if status != http.StatusCreated {
		t.Fatalf("upsert status = %d, body = %s", status, body)
	}

	status, body = env.do(t, http.MethodDelete, "/api/catalog/items/movie-local?deleteFiles=true", adminToken, nil)
	if status != http.StatusNoContent {
		t.Fatalf("delete status = %d, body = %s", status, body)
	}
	if _, err := os.Stat(filePath); !os.IsNotExist(err) {
		t.Fatalf("local file was not removed from disk: %v", err)
	}
}

func TestAzureBlobStreamAndUploadPresign(t *testing.T) {
	env := newTestEnv(t)
	adminToken := env.setupAdmin(t)
	storageID := createAzureStorage(t, env, adminToken)

	status, body := env.do(t, http.MethodGet,
		"/api/stream-url?storageId="+storageID+"&key=movies/x.mkv", adminToken, nil)
	if status != http.StatusOK {
		t.Fatalf("azure stream-url status = %d, body = %s", status, body)
	}
	stream := decodeJSONMap(t, body)
	streamURL, _ := stream["url"].(string)
	for _, want := range []string{"myaccount.blob.core.windows.net", "sig=", "sp=r", "sv=2022-11-02"} {
		if !strings.Contains(streamURL, want) {
			t.Errorf("azure stream url missing %q: %s", want, streamURL)
		}
	}
	if stream["expiresIn"].(float64) != 3600 {
		t.Errorf("azure stream expiresIn = %v, want 3600", stream["expiresIn"])
	}

	status, body = env.do(t, http.MethodPost, "/api/uploads/presign", adminToken, map[string]any{
		"storageId":   storageID,
		"key":         "movies/y.mkv",
		"contentType": "video/x-matroska",
	})
	if status != http.StatusOK {
		t.Fatalf("azure upload presign status = %d, body = %s", status, body)
	}
	upload := decodeJSONMap(t, body)
	if !strings.Contains(upload["url"].(string), "sp=cw") {
		t.Errorf("azure upload url is not write-permissioned: %s", upload["url"])
	}
	headers, _ := upload["headers"].(map[string]any)
	if headers["x-ms-blob-type"] != "BlockBlob" {
		t.Fatalf("azure upload presign missing x-ms-blob-type header: %v", upload["headers"])
	}
}

func TestUserStorageScoping(t *testing.T) {
	env := newTestEnv(t)
	adminToken := env.setupAdmin(t)

	storageA := createTestStorage(t, env, adminToken)
	storageB := createTestStorage(t, env, adminToken)

	env.createUser(t, adminToken, "viewer", "user")
	viewerID := userIDByName(t, env, adminToken, "viewer")
	viewerToken := env.login(t, "viewer", "password123")

	for _, spec := range []struct{ id, storage string }{
		{"item-a", storageA},
		{"item-b", storageB},
	} {
		status, body := env.do(t, http.MethodPost, "/api/catalog/items", adminToken, map[string]any{
			"id": spec.id, "libraryId": "movies", "type": "movie", "title": spec.id,
			"storageId": spec.storage,
		})
		if status != http.StatusCreated {
			t.Fatalf("create item %s status = %d, body = %s", spec.id, status, body)
		}
	}

	// A non-admin with no restriction sees every storage (backward-compatible).
	status, body := env.do(t, http.MethodGet, "/api/storages/stats", viewerToken, nil)
	if status != http.StatusOK {
		t.Fatalf("default stats status = %d", status)
	}
	if n := len(decodeJSONMap(t, body)["storages"].([]any)); n != 2 {
		t.Fatalf("default stats count = %d, want 2", n)
	}

	// Restrict the viewer to storage A.
	status, body = env.do(t, http.MethodPut, "/api/admin/users/"+viewerID+"/storages", adminToken, map[string]any{
		"restrictStorages": true,
		"storageIds":       []string{storageA},
	})
	if status != http.StatusOK {
		t.Fatalf("set storage access status = %d, body = %s", status, body)
	}
	updated := decodeJSONMap(t, body)
	if updated["restrictStorages"] != true {
		t.Fatalf("restrictStorages not reflected: %s", body)
	}

	// Forbidden storage is rejected on stream-url; allowed storage is served.
	status, _ = env.do(t, http.MethodGet, "/api/stream-url?storageId="+storageB+"&key=x.mkv", viewerToken, nil)
	if status != http.StatusForbidden {
		t.Fatalf("forbidden stream-url status = %d, want 403", status)
	}
	status, _ = env.do(t, http.MethodGet, "/api/stream-url?storageId="+storageA+"&key=x.mkv", viewerToken, nil)
	if status != http.StatusOK {
		t.Fatalf("allowed stream-url status = %d, want 200", status)
	}

	// The catalog is filtered to the allowed storage.
	status, body = env.do(t, http.MethodGet, "/api/catalog", viewerToken, nil)
	if status != http.StatusOK {
		t.Fatalf("catalog status = %d", status)
	}
	items, _ := decodeJSONMap(t, body)["items"].([]any)
	if len(items) != 1 {
		t.Fatalf("filtered catalog count = %d, want 1", len(items))
	}
	if items[0].(map[string]any)["id"] != "item-a" {
		t.Fatalf("filtered catalog item = %v, want item-a", items[0])
	}

	// Stats are filtered to the allowed storage.
	status, body = env.do(t, http.MethodGet, "/api/storages/stats", viewerToken, nil)
	if status != http.StatusOK {
		t.Fatalf("restricted stats status = %d", status)
	}
	stats, _ := decodeJSONMap(t, body)["storages"].([]any)
	if len(stats) != 1 || stats[0].(map[string]any)["storageId"] != storageA {
		t.Fatalf("restricted stats = %v, want only %s", stats, storageA)
	}

	// The admin list exposes the scope so the UI can render the editor.
	status, body = env.do(t, http.MethodGet, "/api/admin/users", adminToken, nil)
	if status != http.StatusOK {
		t.Fatalf("list users status = %d", status)
	}
	found := false
	for _, raw := range decodeJSONMap(t, body)["users"].([]any) {
		user := raw.(map[string]any)
		if user["username"] != "viewer" {
			continue
		}
		found = true
		if user["restrictStorages"] != true {
			t.Errorf("viewer restrictStorages = %v, want true", user["restrictStorages"])
		}
		ids, _ := user["storageIds"].([]any)
		if len(ids) != 1 || ids[0] != storageA {
			t.Errorf("viewer storageIds = %v, want [%s]", ids, storageA)
		}
	}
	if !found {
		t.Fatalf("viewer not present in admin user list")
	}

	// Explicitly granting zero storages hides everything bound to a storage.
	status, body = env.do(t, http.MethodPut, "/api/admin/users/"+viewerID+"/storages", adminToken, map[string]any{
		"restrictStorages": true,
		"storageIds":       []string{},
	})
	if status != http.StatusOK {
		t.Fatalf("zero-access set status = %d, body = %s", status, body)
	}
	status, body = env.do(t, http.MethodGet, "/api/storages/stats", viewerToken, nil)
	if status != http.StatusOK {
		t.Fatalf("zero-access stats status = %d", status)
	}
	if n := len(decodeJSONMap(t, body)["storages"].([]any)); n != 0 {
		t.Fatalf("zero-access stats count = %d, want 0", n)
	}
}
