// Package db owns the SQLite connection and the persisted schema for the
// Medea hub server. It uses the pure-Go modernc.org/sqlite driver so the final
// binary has zero cgo dependencies.
package db

import (
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"strings"
	"time"

	_ "modernc.org/sqlite" // registers the "sqlite" driver
)

// ErrNotFound is returned by select helpers when no row matches.
var ErrNotFound = errors.New("not found")

// DB wraps the underlying *sql.DB.
type DB struct {
	SQL *sql.DB
}

// Open opens (creating if needed) the SQLite database at path, enables WAL and
// foreign keys, and runs the idempotent schema migration.
func Open(path string) (*DB, error) {
	dsn := "file:" + path +
		"?_pragma=busy_timeout(5000)" +
		"&_pragma=journal_mode(WAL)" +
		"&_pragma=foreign_keys(ON)" +
		"&_pragma=synchronous(NORMAL)"

	sqlDB, err := sql.Open("sqlite", dsn)
	if err != nil {
		return nil, fmt.Errorf("db: open: %w", err)
	}

	// SQLite allows one writer; a small pool with a busy timeout keeps the
	// server predictable under the tiny concurrency of a personal hub.
	sqlDB.SetMaxOpenConns(1)
	sqlDB.SetConnMaxLifetime(0)
	sqlDB.SetMaxIdleConns(1)

	if err := sqlDB.Ping(); err != nil {
		sqlDB.Close()
		return nil, fmt.Errorf("db: ping: %w", err)
	}
	for _, pragma := range []string{
		"PRAGMA journal_mode=WAL",
		"PRAGMA foreign_keys=ON",
		"PRAGMA busy_timeout=5000",
	} {
		if _, err := sqlDB.Exec(pragma); err != nil {
			sqlDB.Close()
			return nil, fmt.Errorf("db: %s: %w", pragma, err)
		}
	}

	d := &DB{SQL: sqlDB}
	if err := d.migrate(); err != nil {
		sqlDB.Close()
		return nil, err
	}
	return d, nil
}

// Close releases the database handle.
func (d *DB) Close() error { return d.SQL.Close() }

const schema = `
CREATE TABLE IF NOT EXISTS users (
    id            TEXT PRIMARY KEY,
    username      TEXT NOT NULL UNIQUE,
    password_hash TEXT NOT NULL,
    role          TEXT NOT NULL DEFAULT 'user' CHECK (role IN ('admin','user')),
    created_at    TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS storage_nodes (
    id                TEXT PRIMARY KEY,
    name              TEXT NOT NULL,
    type              TEXT NOT NULL DEFAULT 's3',
    endpoint          TEXT NOT NULL,
    bucket            TEXT NOT NULL,
    region            TEXT NOT NULL DEFAULT 'garage',
    access_key        TEXT NOT NULL,
    secret_key        TEXT NOT NULL,
    path_style        INTEGER NOT NULL DEFAULT 1,
    max_storage_bytes INTEGER,
    created_at        TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS media_items (
    id             TEXT PRIMARY KEY,
    storage_id     TEXT REFERENCES storage_nodes(id) ON DELETE SET NULL,
    library_type   TEXT NOT NULL,
    title          TEXT NOT NULL,
    original_title TEXT,
    year           INTEGER,
    overview       TEXT,
    poster_key     TEXT,
    backdrop_key   TEXT,
    genres_json    TEXT,
    rating         REAL,
    storage_key    TEXT,
    size_bytes     INTEGER,
    created_at     TEXT NOT NULL,
    updated_at     TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS episodes (
    id             TEXT PRIMARY KEY,
    media_item_id  TEXT NOT NULL REFERENCES media_items(id) ON DELETE CASCADE,
    season_number  INTEGER NOT NULL DEFAULT 1,
    episode_number INTEGER NOT NULL DEFAULT 1,
    title          TEXT,
    storage_key    TEXT NOT NULL,
    subtitles_json TEXT,
    duration_sec   INTEGER,
    size_bytes     INTEGER
);

CREATE TABLE IF NOT EXISTS watch_progress (
    user_id      TEXT NOT NULL,
    item_id      TEXT NOT NULL,
    position_sec INTEGER NOT NULL DEFAULT 0,
    duration_sec INTEGER NOT NULL DEFAULT 0,
    completed    INTEGER NOT NULL DEFAULT 0,
    updated_at   TEXT NOT NULL,
    PRIMARY KEY (user_id, item_id)
);

-- user_storage_access scopes a non-admin account to a subset of storage nodes.
-- It is only consulted when users.restrict_storages = 1; otherwise the account
-- may see every storage node (the backward-compatible default).
CREATE TABLE IF NOT EXISTS user_storage_access (
    user_id    TEXT NOT NULL,
    storage_id TEXT NOT NULL,
    PRIMARY KEY (user_id, storage_id)
);

CREATE INDEX IF NOT EXISTS idx_episodes_media_item ON episodes(media_item_id);
CREATE INDEX IF NOT EXISTS idx_watch_progress_user ON watch_progress(user_id);
CREATE INDEX IF NOT EXISTS idx_media_items_storage ON media_items(storage_id);
CREATE INDEX IF NOT EXISTS idx_user_storage_access_user ON user_storage_access(user_id);
`

func (d *DB) migrate() error {
	if _, err := d.SQL.Exec(schema); err != nil {
		return fmt.Errorf("db: migrate: %w", err)
	}

	// Additive migrations for databases created by earlier releases.
	// CREATE TABLE IF NOT EXISTS never alters an existing table, so columns added
	// after v1 are applied here. Duplicate-column errors are ignored, which keeps
	// this fully idempotent for fresh and upgraded databases alike.
	additive := []string{
		`ALTER TABLE users ADD COLUMN restrict_storages INTEGER NOT NULL DEFAULT 0`,
		`ALTER TABLE storage_nodes ADD COLUMN max_storage_bytes INTEGER`,
		`ALTER TABLE media_items ADD COLUMN size_bytes INTEGER`,
		`ALTER TABLE episodes ADD COLUMN size_bytes INTEGER`,
		`ALTER TABLE episodes ADD COLUMN overview TEXT`,
		`ALTER TABLE episodes ADD COLUMN air_date TEXT`,
		`ALTER TABLE episodes ADD COLUMN still_url TEXT`,
		`ALTER TABLE episodes ADD COLUMN runtime_min INTEGER`,
	}
	for _, stmt := range additive {
		if _, err := d.SQL.Exec(stmt); err != nil && !isDuplicateColumn(err) {
			return fmt.Errorf("db: migrate: %w", err)
		}
	}
	return nil
}

// isDuplicateColumn reports whether err is SQLite's "duplicate column name"
// error, which an idempotent ALTER TABLE migration is expected to hit once the
// column already exists.
func isDuplicateColumn(err error) bool {
	return err != nil && strings.Contains(strings.ToLower(err.Error()), "duplicate column name")
}

// NowISO returns the current UTC time in a fixed-width RFC 3339 layout. The
// fixed nanoseconds keep timestamp strings lexicographically sortable, which
// the Last-Write-Wins progress upsert relies on.
func NowISO() string {
	return time.Now().UTC().Format(timeLayout)
}

const timeLayout = "2006-01-02T15:04:05.000000000Z"

// NormalizeTime converts an incoming ISO-8601 string into the canonical fixed
// width UTC layout used by the database. Invalid input falls back to now.
func NormalizeTime(value string) string {
	value = strings.TrimSpace(value)
	if value == "" {
		return NowISO()
	}
	layouts := []string{
		time.RFC3339Nano,
		time.RFC3339,
		"2006-01-02T15:04:05.000Z",
		"2006-01-02 15:04:05",
	}
	for _, layout := range layouts {
		if t, err := time.Parse(layout, value); err == nil {
			return t.UTC().Format(timeLayout)
		}
	}
	return NowISO()
}

// NewID returns a random 128-bit identifier rendered as 32 hex characters.
func NewID() string {
	var b [16]byte
	if _, err := rand.Read(b[:]); err != nil {
		// crypto/rand should never fail; fall back to time to stay alive.
		return fmt.Sprintf("%032x", time.Now().UnixNano())
	}
	return hex.EncodeToString(b[:])
}
