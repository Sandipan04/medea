package localfs

import (
	"errors"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestSignVerifyRoundTrip(t *testing.T) {
	secret := []byte("test-secret")
	tok := Token{StorageID: "s1", Key: "movies/Film/file.mkv", Method: "GET", Exp: time.Now().Add(time.Hour).Unix()}

	signed, err := SignToken(secret, tok)
	if err != nil {
		t.Fatalf("sign: %v", err)
	}
	got, err := VerifyToken(secret, signed, time.Now())
	if err != nil {
		t.Fatalf("verify: %v", err)
	}
	if got.StorageID != tok.StorageID || got.Key != tok.Key || got.Method != tok.Method {
		t.Fatalf("decoded token mismatch: %+v", got)
	}
}

func TestVerifyRejectsTampered(t *testing.T) {
	secret := []byte("test-secret")
	signed, err := SignToken(secret, Token{StorageID: "s1", Key: "a.mkv", Method: "GET", Exp: time.Now().Add(time.Hour).Unix()})
	if err != nil {
		t.Fatalf("sign: %v", err)
	}

	if _, err := VerifyToken([]byte("wrong-secret"), signed, time.Now()); !errors.Is(err, ErrInvalidToken) {
		t.Fatalf("wrong secret err = %v, want ErrInvalidToken", err)
	}
	if _, err := VerifyToken(secret, signed+"x", time.Now()); !errors.Is(err, ErrInvalidToken) {
		t.Fatalf("tampered err = %v, want ErrInvalidToken", err)
	}
	if _, err := VerifyToken(secret, "not-a-token", time.Now()); !errors.Is(err, ErrInvalidToken) {
		t.Fatalf("malformed err = %v, want ErrInvalidToken", err)
	}
}

func TestVerifyRejectsExpired(t *testing.T) {
	secret := []byte("test-secret")
	signed, err := SignToken(secret, Token{StorageID: "s1", Key: "a.mkv", Method: "GET", Exp: time.Now().Add(-time.Minute).Unix()})
	if err != nil {
		t.Fatalf("sign: %v", err)
	}
	if _, err := VerifyToken(secret, signed, time.Now()); !errors.Is(err, ErrExpired) {
		t.Fatalf("expired err = %v, want ErrExpired", err)
	}
}

func TestResolveInsideRoot(t *testing.T) {
	root := t.TempDir()
	got, err := Resolve(root, "movies/Film/file.mkv")
	if err != nil {
		t.Fatalf("resolve: %v", err)
	}
	want := filepath.Join(root, "movies", "Film", "file.mkv")
	if got != want {
		t.Fatalf("resolve = %q, want %q", got, want)
	}

	// A leading slash is anchored inside the root, not the filesystem root.
	anchored, err := Resolve(root, "/movies/x.mkv")
	if err != nil {
		t.Fatalf("resolve leading slash: %v", err)
	}
	if anchored != filepath.Join(root, "movies", "x.mkv") {
		t.Fatalf("anchored = %q", anchored)
	}
}

func TestResolveRejectsTraversal(t *testing.T) {
	root := t.TempDir()
	for _, key := range []string{
		"../../etc/passwd",
		"..",
		"movies/../../../secret",
		"..\\..\\windows\\system32",
		"",
	} {
		if _, err := Resolve(root, key); !errors.Is(err, ErrUnsafePath) {
			t.Errorf("Resolve(%q) err = %v, want ErrUnsafePath", key, err)
		}
	}
}

func TestDirSizeAndDelete(t *testing.T) {
	root := t.TempDir()

	missing, err := DirSize(root)
	if err != nil || missing != 0 {
		t.Fatalf("empty DirSize = (%d, %v), want (0, nil)", missing, err)
	}

	sub := filepath.Join(root, "movies", "Film")
	if err := os.MkdirAll(sub, 0o750); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	file := filepath.Join(sub, "file.mkv")
	if err := os.WriteFile(file, []byte("0123456789"), 0o600); err != nil {
		t.Fatalf("write: %v", err)
	}

	size, err := DirSize(root)
	if err != nil {
		t.Fatalf("DirSize: %v", err)
	}
	if size != 10 {
		t.Fatalf("DirSize = %d, want 10", size)
	}

	if err := Delete(root, "movies/Film/file.mkv"); err != nil {
		t.Fatalf("Delete: %v", err)
	}
	if _, err := os.Stat(file); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("file still exists after delete: %v", err)
	}
	// Empty parent directories should be pruned up to the root.
	if _, err := os.Stat(sub); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("empty parent dir was not pruned: %v", err)
	}
	// Deleting a missing file is a no-op.
	if err := Delete(root, "movies/Film/file.mkv"); err != nil {
		t.Fatalf("idempotent Delete: %v", err)
	}
}
