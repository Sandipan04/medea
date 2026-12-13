package s3

import (
	"encoding/hex"
	"net/url"
	"strings"
	"testing"
	"time"
)

func testNode() StorageNode {
	return StorageNode{
		ID:        "node-1",
		Name:      "garage",
		Type:      "s3",
		Endpoint:  "https://garage.example.com",
		Bucket:    "my-site-bucket",
		Region:    "garage",
		AccessKey: "AKIDEXAMPLE",
		SecretKey: "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY",
		PathStyle: true,
	}
}

func TestPresignGetPathStyleGarage(t *testing.T) {
	node := testNode()
	now := time.Date(2024, 1, 2, 3, 4, 5, 0, time.UTC)
	key := "media/movies/dune part two/film.mkv"

	raw, err := presignAt("GET", node, key, 3600, nil, now)
	if err != nil {
		t.Fatalf("presign: %v", err)
	}

	parsed, err := url.Parse(raw)
	if err != nil {
		t.Fatalf("parse url: %v", err)
	}
	if parsed.Scheme != "https" {
		t.Errorf("scheme = %q, want https", parsed.Scheme)
	}
	if parsed.Host != "garage.example.com" {
		t.Errorf("host = %q", parsed.Host)
	}
	// Path-style addressing: /<bucket>/<key with slashes preserved>.
	if got, want := parsed.EscapedPath(), "/my-site-bucket/media/movies/dune%20part%20two/film.mkv"; got != want {
		t.Errorf("escaped path = %q, want %q", got, want)
	}

	q := parsed.Query()
	checks := map[string]string{
		"X-Amz-Algorithm":     "AWS4-HMAC-SHA256",
		"X-Amz-Credential":    "AKIDEXAMPLE/20240102/garage/s3/aws4_request",
		"X-Amz-Date":          "20240102T030405Z",
		"X-Amz-Expires":       "3600",
		"X-Amz-SignedHeaders": "host",
	}
	for name, want := range checks {
		if got := q.Get(name); got != want {
			t.Errorf("%s = %q, want %q", name, got, want)
		}
	}

	signature := q.Get("X-Amz-Signature")
	if len(signature) != 64 {
		t.Fatalf("signature length = %d, want 64 (%q)", len(signature), signature)
	}
	if _, err := hex.DecodeString(signature); err != nil {
		t.Errorf("signature is not hex: %v", err)
	}
}

func TestPresignIsDeterministic(t *testing.T) {
	node := testNode()
	now := time.Date(2024, 1, 2, 3, 4, 5, 0, time.UTC)

	first, err := presignAt("GET", node, "media/movies/a.mkv", 900, nil, now)
	if err != nil {
		t.Fatalf("first presign: %v", err)
	}
	second, err := presignAt("GET", node, "media/movies/a.mkv", 900, nil, now)
	if err != nil {
		t.Fatalf("second presign: %v", err)
	}
	if first != second {
		t.Errorf("presign is not deterministic with a fixed clock")
	}
}

func TestPresignMethodChangesSignature(t *testing.T) {
	node := testNode()
	now := time.Date(2024, 1, 2, 3, 4, 5, 0, time.UTC)

	getURL, err := presignAt("GET", node, "media/movies/a.mkv", 3600, nil, now)
	if err != nil {
		t.Fatalf("get presign: %v", err)
	}
	putURL, err := presignAt("PUT", node, "media/movies/a.mkv", 3600, nil, now)
	if err != nil {
		t.Fatalf("put presign: %v", err)
	}

	getSig := mustParse(t, getURL).Query().Get("X-Amz-Signature")
	putSig := mustParse(t, putURL).Query().Get("X-Amz-Signature")
	if getSig == putSig {
		t.Errorf("GET and PUT produced the same signature")
	}
}

func TestPresignPutSignsContentType(t *testing.T) {
	node := testNode()
	now := time.Date(2024, 1, 2, 3, 4, 5, 0, time.UTC)

	raw, err := presignAt("PUT", node, "media/movies/a.mkv", 3600,
		map[string]string{"Content-Type": "video/x-matroska"}, now)
	if err != nil {
		t.Fatalf("presign: %v", err)
	}
	parsed := mustParse(t, raw)
	if got := parsed.Query().Get("X-Amz-SignedHeaders"); got != "content-type;host" {
		t.Errorf("signed headers = %q, want content-type;host", got)
	}
	if !strings.Contains(raw, "X-Amz-Signature=") {
		t.Errorf("URL is missing signature")
	}
}

func TestPresignEndpointWithPortAndPrefix(t *testing.T) {
	node := testNode()
	node.Endpoint = "http://127.0.0.1:3900/base/"
	now := time.Date(2024, 1, 2, 3, 4, 5, 0, time.UTC)

	raw, err := presignAt("GET", node, "a/b.txt", 60, nil, now)
	if err != nil {
		t.Fatalf("presign: %v", err)
	}
	parsed := mustParse(t, raw)
	if parsed.Host != "127.0.0.1:3900" {
		t.Errorf("host = %q, want 127.0.0.1:3900", parsed.Host)
	}
	if got := parsed.EscapedPath(); got != "/base/my-site-bucket/a/b.txt" {
		t.Errorf("path = %q", got)
	}
}

func TestPresignClampsExpiry(t *testing.T) {
	node := testNode()
	now := time.Date(2024, 1, 2, 3, 4, 5, 0, time.UTC)

	raw, err := presignAt("GET", node, "a.txt", 10_000_000, nil, now)
	if err != nil {
		t.Fatalf("presign: %v", err)
	}
	if got := mustParse(t, raw).Query().Get("X-Amz-Expires"); got != "604800" {
		t.Errorf("expiry = %q, want 604800", got)
	}
}

func TestPresignRejectsIncompleteNode(t *testing.T) {
	node := testNode()
	node.SecretKey = ""
	if _, err := PresignURL("GET", node, "a.txt", 3600); err == nil {
		t.Fatal("expected an error for missing secret key")
	}
}

func mustParse(t *testing.T, raw string) *url.URL {
	t.Helper()
	parsed, err := url.Parse(raw)
	if err != nil {
		t.Fatalf("parse url %q: %v", raw, err)
	}
	return parsed
}
