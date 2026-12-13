package db

import (
	"fmt"
	"strings"
)

// Progress is one watch position. It mirrors the client's WatchProgress JSON.
type Progress struct {
	ItemID      string `json:"itemId"`
	PositionSec int64  `json:"positionSec"`
	DurationSec int64  `json:"durationSec"`
	Completed   bool   `json:"completed"`
	UpdatedAt   string `json:"updatedAt"`
}

// UpsertProgress applies a single Last-Write-Wins update. It returns true when
// the row was inserted or updated, and false when the incoming timestamp was
// older than what is already stored (the stale write is ignored).
func (d *DB) UpsertProgress(userID string, p Progress) (bool, error) {
	p.ItemID = strings.TrimSpace(p.ItemID)
	if p.ItemID == "" {
		return false, fmt.Errorf("db: progress item id is required")
	}
	p.UpdatedAt = NormalizeTime(p.UpdatedAt)

	res, err := d.SQL.Exec(
		`INSERT INTO watch_progress (user_id, item_id, position_sec, duration_sec, completed, updated_at)
		 VALUES (?, ?, ?, ?, ?, ?)
		 ON CONFLICT(user_id, item_id) DO UPDATE SET
		    position_sec = excluded.position_sec,
		    duration_sec = excluded.duration_sec,
		    completed    = excluded.completed,
		    updated_at   = excluded.updated_at
		 WHERE excluded.updated_at >= watch_progress.updated_at`,
		userID, p.ItemID, p.PositionSec, p.DurationSec, boolToInt(p.Completed), p.UpdatedAt,
	)
	if err != nil {
		return false, fmt.Errorf("db: upsert progress: %w", err)
	}
	n, err := res.RowsAffected()
	if err != nil {
		return false, fmt.Errorf("db: upsert progress rows: %w", err)
	}
	return n > 0, nil
}

// UpsertProgressBatch applies many updates atomically and returns how many rows
// were actually written (stale entries are skipped).
func (d *DB) UpsertProgressBatch(userID string, entries []Progress) (int, error) {
	tx, err := d.SQL.Begin()
	if err != nil {
		return 0, fmt.Errorf("db: begin progress batch: %w", err)
	}
	defer tx.Rollback()

	applied := 0
	for _, p := range entries {
		p.ItemID = strings.TrimSpace(p.ItemID)
		if p.ItemID == "" {
			continue
		}
		p.UpdatedAt = NormalizeTime(p.UpdatedAt)
		res, err := tx.Exec(
			`INSERT INTO watch_progress (user_id, item_id, position_sec, duration_sec, completed, updated_at)
			 VALUES (?, ?, ?, ?, ?, ?)
			 ON CONFLICT(user_id, item_id) DO UPDATE SET
			    position_sec = excluded.position_sec,
			    duration_sec = excluded.duration_sec,
			    completed    = excluded.completed,
			    updated_at   = excluded.updated_at
			 WHERE excluded.updated_at >= watch_progress.updated_at`,
			userID, p.ItemID, p.PositionSec, p.DurationSec, boolToInt(p.Completed), p.UpdatedAt,
		)
		if err != nil {
			return applied, fmt.Errorf("db: upsert progress %s: %w", p.ItemID, err)
		}
		if n, err := res.RowsAffected(); err == nil && n > 0 {
			applied++
		}
	}
	if err := tx.Commit(); err != nil {
		return applied, fmt.Errorf("db: commit progress batch: %w", err)
	}
	return applied, nil
}

// ListProgress returns only the given user's rows, so users can never observe
// one another's watch state.
func (d *DB) ListProgress(userID string) ([]Progress, error) {
	rows, err := d.SQL.Query(
		`SELECT item_id, position_sec, duration_sec, completed, updated_at
		 FROM watch_progress WHERE user_id = ? ORDER BY updated_at DESC`,
		userID,
	)
	if err != nil {
		return nil, fmt.Errorf("db: list progress: %w", err)
	}
	defer rows.Close()

	entries := make([]Progress, 0, 16)
	for rows.Next() {
		var (
			p         Progress
			completed int
		)
		if err := rows.Scan(&p.ItemID, &p.PositionSec, &p.DurationSec, &completed, &p.UpdatedAt); err != nil {
			return nil, fmt.Errorf("db: scan progress: %w", err)
		}
		p.Completed = completed != 0
		entries = append(entries, p)
	}
	return entries, rows.Err()
}

func boolToInt(value bool) int {
	if value {
		return 1
	}
	return 0
}
