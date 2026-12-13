package azure

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"net/url"
	"strings"
	"testing"
	"time"

	"github.com/Sandipan04/medea/server/internal/s3"
)

// testNode returns a node whose SecretKey is a real base64-encoded key so the
// HMAC path is exercised exactly as it would be in production.
func testNode() s3.StorageNode {
	key := base64.StdEncoding.EncodeToString([]byte("this-is-a-32-byte-account-key!!"))
	return s3.StorageNode{
		ID:        "az1",
		Name:      "azure",
		Type:      "azure_blob",
		Endpoint:  "https://myaccount.blob.core.windows.net",
		Bucket:    "media",
		AccessKey: "myaccount",
		SecretKey: key,
	}
}

// expectedSignature recomputes the service SAS signature independently of the
// implementation so the test verifies the canonical string-to-sign layout.
func expectedSignature(t *testing.T, node s3.StorageNode, permissions, resource, blob, expiry string) string {
	t.Helper()
	key, err := base64.StdEncoding.DecodeString(node.SecretKey)
	if err != nil {
		t.Fatalf("decode key: %v", err)
	}
	canonicalizedResource := "/blob/" + node.AccessKey + "/" + node.Bucket
	if resource == "b" {
		canonicalizedResource += "/" + blob
	}
	stringToSign := strings.Join([]string{
		permissions,
		"",
		expiry,
		canonicalizedResource,
		"",
		"",
		"https",
		sasVersion,
		resource,
		"",
		"",
		"",
		"",
		"",
		"",
		"",
	}, "\n")
	mac := hmac.New(sha256.New, key)
	mac.Write([]byte(stringToSign))
	return base64.StdEncoding.EncodeToString(mac.Sum(nil))
}

func TestStreamURLSignature(t *testing.T) {
	node := testNode()
	raw, err := StreamURL(node, "movies/Film/file.mkv", 3600)
	if err != nil {
		t.Fatalf("StreamURL: %v", err)
	}

	parsed, err := url.Parse(raw)
	if err != nil {
		t.Fatalf("parse url: %v", err)
	}
	if parsed.Host != "myaccount.blob.core.windows.net" {
		t.Errorf("host = %q", parsed.Host)
	}
	if !strings.Contains(parsed.Path, "/media/movies/Film/file.mkv") {
		t.Errorf("path = %q", parsed.Path)
	}

	q := parsed.Query()
	if q.Get("sv") != sasVersion {
		t.Errorf("sv = %q, want %q", q.Get("sv"), sasVersion)
	}
	if q.Get("sr") != "b" {
		t.Errorf("sr = %q, want b", q.Get("sr"))
	}
	if q.Get("sp") != "r" {
		t.Errorf("sp = %q, want r", q.Get("sp"))
	}
	if q.Get("spr") != "https" {
		t.Errorf("spr = %q, want https", q.Get("spr"))
	}

	want := expectedSignature(t, node, "r", "b", "movies/Film/file.mkv", q.Get("se"))
	if q.Get("sig") != want {
		t.Fatalf("signature mismatch:\n got %q\nwant %q", q.Get("sig"), want)
	}
}

func TestUploadAndDeletePermissions(t *testing.T) {
	node := testNode()
	upload, err := UploadURL(node, "a/b.mkv", 3600)
	if err != nil {
		t.Fatalf("UploadURL: %v", err)
	}
	if sp := mustQuery(t, upload).Get("sp"); sp != "cw" {
		t.Errorf("upload sp = %q, want cw", sp)
	}

	del, err := DeleteURL(node, "a/b.mkv", 3600)
	if err != nil {
		t.Fatalf("DeleteURL: %v", err)
	}
	if sp := mustQuery(t, del).Get("sp"); sp != "d" {
		t.Errorf("delete sp = %q, want d", sp)
	}
}

func TestSASExcludesSecretAndUsesExpiry(t *testing.T) {
	node := testNode()
	before := time.Now().UTC()
	raw, err := StreamURL(node, "x.mkv", 120)
	if err != nil {
		t.Fatalf("StreamURL: %v", err)
	}
	if strings.Contains(raw, node.SecretKey) {
		t.Fatalf("signed URL leaked the account key")
	}

	se := mustQuery(t, raw).Get("se")
	expiry, err := time.Parse(timeLayout, se)
	if err != nil {
		t.Fatalf("parse se %q: %v", se, err)
	}
	delta := expiry.Sub(before)
	if delta < 110*time.Second || delta > 130*time.Second {
		t.Fatalf("expiry delta = %v, want ~120s", delta)
	}
}

func TestSASValuesRejectsIncompleteCredentials(t *testing.T) {
	node := testNode()
	node.SecretKey = ""
	if _, err := StreamURL(node, "x.mkv", 60); err == nil {
		t.Fatal("expected error for missing account key")
	}
}

func mustQuery(t *testing.T, raw string) url.Values {
	t.Helper()
	parsed, err := url.Parse(raw)
	if err != nil {
		t.Fatalf("parse url: %v", err)
	}
	return parsed.Query()
}
