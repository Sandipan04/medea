package db

import (
	"database/sql"
	"errors"
	"fmt"
	"strings"
)

// User is a row of the users table.
type User struct {
	ID           string `json:"id"`
	Username     string `json:"username"`
	PasswordHash string `json:"-"`
	Role         string `json:"role"`
	CreatedAt    string `json:"createdAt"`
	// RestrictStorages, when true, scopes a non-admin account to the storage
	// nodes listed in user_storage_access. Admins always see every storage.
	RestrictStorages bool `json:"restrictStorages"`
}

// CountUsers returns the number of accounts. It powers the health endpoint's
// needsSetup flag.
func (d *DB) CountUsers() (int, error) {
	var n int
	if err := d.SQL.QueryRow(`SELECT COUNT(*) FROM users`).Scan(&n); err != nil {
		return 0, fmt.Errorf("db: count users: %w", err)
	}
	return n, nil
}

// CreateUser inserts a user. The caller supplies a pre-hashed password.
func (d *DB) CreateUser(u User) error {
	if u.CreatedAt == "" {
		u.CreatedAt = NowISO()
	}
	_, err := d.SQL.Exec(
		`INSERT INTO users (id, username, password_hash, role, created_at)
		 VALUES (?, ?, ?, ?, ?)`,
		u.ID, u.Username, u.PasswordHash, u.Role, u.CreatedAt,
	)
	if err != nil {
		return fmt.Errorf("db: create user: %w", err)
	}
	return nil
}

// UpsertAdmin inserts an admin account or, when the username already exists,
// updates its password hash and forces the admin role. It is idempotent and
// reports whether a new account was created.
func (d *DB) UpsertAdmin(username, passwordHash string) (bool, error) {
	existing, err := d.GetUserByUsername(username)
	if errors.Is(err, ErrNotFound) {
		user := User{
			ID:           NewID(),
			Username:     username,
			PasswordHash: passwordHash,
			Role:         "admin",
			CreatedAt:    NowISO(),
		}
		if err := d.CreateUser(user); err != nil {
			return false, err
		}
		return true, nil
	}
	if err != nil {
		return false, err
	}

	if _, err := d.SQL.Exec(
		`UPDATE users SET password_hash = ?, role = 'admin' WHERE id = ?`,
		passwordHash, existing.ID,
	); err != nil {
		return false, fmt.Errorf("db: update admin: %w", err)
	}
	return false, nil
}

// GetUserByUsername looks up a user by its unique username.
func (d *DB) GetUserByUsername(username string) (*User, error) {
	return d.scanUser(d.SQL.QueryRow(
		`SELECT id, username, password_hash, role, created_at, restrict_storages
		 FROM users WHERE username = ?`, username,
	))
}

// GetUserByID looks up a user by primary key.
func (d *DB) GetUserByID(id string) (*User, error) {
	return d.scanUser(d.SQL.QueryRow(
		`SELECT id, username, password_hash, role, created_at, restrict_storages
		 FROM users WHERE id = ?`, id,
	))
}

func (d *DB) scanUser(row *sql.Row) (*User, error) {
	var (
		u        User
		restrict int
	)
	err := row.Scan(&u.ID, &u.Username, &u.PasswordHash, &u.Role, &u.CreatedAt, &restrict)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("db: scan user: %w", err)
	}
	u.RestrictStorages = restrict != 0
	return &u, nil
}

// ListUsers returns every account ordered by creation time.
func (d *DB) ListUsers() ([]User, error) {
	rows, err := d.SQL.Query(
		`SELECT id, username, password_hash, role, created_at, restrict_storages
		 FROM users ORDER BY created_at ASC, username ASC`,
	)
	if err != nil {
		return nil, fmt.Errorf("db: list users: %w", err)
	}
	defer rows.Close()

	users := make([]User, 0, 4)
	for rows.Next() {
		var (
			u        User
			restrict int
		)
		if err := rows.Scan(&u.ID, &u.Username, &u.PasswordHash, &u.Role, &u.CreatedAt, &restrict); err != nil {
			return nil, fmt.Errorf("db: scan user: %w", err)
		}
		u.RestrictStorages = restrict != 0
		users = append(users, u)
	}
	return users, rows.Err()
}

// DeleteUser removes a user by id and reports whether a row was deleted. Any
// per-user storage grants are cleared in the same transaction.
func (d *DB) DeleteUser(id string) (bool, error) {
	tx, err := d.SQL.Begin()
	if err != nil {
		return false, fmt.Errorf("db: begin delete user: %w", err)
	}
	defer tx.Rollback()

	if _, err := tx.Exec(`DELETE FROM user_storage_access WHERE user_id = ?`, id); err != nil {
		return false, fmt.Errorf("db: delete user storage access: %w", err)
	}
	res, err := tx.Exec(`DELETE FROM users WHERE id = ?`, id)
	if err != nil {
		return false, fmt.Errorf("db: delete user: %w", err)
	}
	n, err := res.RowsAffected()
	if err != nil {
		return false, fmt.Errorf("db: delete user rows: %w", err)
	}
	if err := tx.Commit(); err != nil {
		return false, fmt.Errorf("db: commit delete user: %w", err)
	}
	return n > 0, nil
}

// UserStorageIDs returns the storage nodes explicitly granted to a user,
// ordered for stable API output. It is meaningful only when the user has
// restrict_storages enabled; callers decide how to interpret an empty result.
func (d *DB) UserStorageIDs(userID string) ([]string, error) {
	rows, err := d.SQL.Query(
		`SELECT storage_id FROM user_storage_access WHERE user_id = ? ORDER BY storage_id ASC`,
		userID,
	)
	if err != nil {
		return nil, fmt.Errorf("db: list user storage access: %w", err)
	}
	defer rows.Close()

	ids := make([]string, 0, 4)
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			return nil, fmt.Errorf("db: scan user storage access: %w", err)
		}
		ids = append(ids, id)
	}
	return ids, rows.Err()
}

// SetUserStorageAccess replaces a user's storage grants and restrict flag in a
// single transaction. Empty and duplicate ids are ignored, so clients may send
// the checked storage nodes verbatim.
func (d *DB) SetUserStorageAccess(userID string, restrict bool, storageIDs []string) error {
	restrictValue := 0
	if restrict {
		restrictValue = 1
	}

	tx, err := d.SQL.Begin()
	if err != nil {
		return fmt.Errorf("db: begin storage access: %w", err)
	}
	defer tx.Rollback()

	if _, err := tx.Exec(`UPDATE users SET restrict_storages = ? WHERE id = ?`, restrictValue, userID); err != nil {
		return fmt.Errorf("db: update restrict flag: %w", err)
	}
	if _, err := tx.Exec(`DELETE FROM user_storage_access WHERE user_id = ?`, userID); err != nil {
		return fmt.Errorf("db: clear user storage access: %w", err)
	}

	seen := make(map[string]struct{}, len(storageIDs))
	for _, id := range storageIDs {
		id = strings.TrimSpace(id)
		if id == "" {
			continue
		}
		if _, ok := seen[id]; ok {
			continue
		}
		seen[id] = struct{}{}
		if _, err := tx.Exec(
			`INSERT OR IGNORE INTO user_storage_access (user_id, storage_id) VALUES (?, ?)`,
			userID, id,
		); err != nil {
			return fmt.Errorf("db: grant storage access: %w", err)
		}
	}

	if err := tx.Commit(); err != nil {
		return fmt.Errorf("db: commit storage access: %w", err)
	}
	return nil
}

// CountAdmins returns how many admins exist, used to protect the last admin.
func (d *DB) CountAdmins() (int, error) {
	var n int
	if err := d.SQL.QueryRow(`SELECT COUNT(*) FROM users WHERE role = 'admin'`).Scan(&n); err != nil {
		return 0, fmt.Errorf("db: count admins: %w", err)
	}
	return n, nil
}
