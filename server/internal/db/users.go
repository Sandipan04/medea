package db

import (
	"database/sql"
	"errors"
	"fmt"
)

// User is a row of the users table.
type User struct {
	ID           string `json:"id"`
	Username     string `json:"username"`
	PasswordHash string `json:"-"`
	Role         string `json:"role"`
	CreatedAt    string `json:"createdAt"`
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
		`SELECT id, username, password_hash, role, created_at
		 FROM users WHERE username = ?`, username,
	))
}

// GetUserByID looks up a user by primary key.
func (d *DB) GetUserByID(id string) (*User, error) {
	return d.scanUser(d.SQL.QueryRow(
		`SELECT id, username, password_hash, role, created_at
		 FROM users WHERE id = ?`, id,
	))
}

func (d *DB) scanUser(row *sql.Row) (*User, error) {
	var u User
	err := row.Scan(&u.ID, &u.Username, &u.PasswordHash, &u.Role, &u.CreatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("db: scan user: %w", err)
	}
	return &u, nil
}

// ListUsers returns every account ordered by creation time.
func (d *DB) ListUsers() ([]User, error) {
	rows, err := d.SQL.Query(
		`SELECT id, username, password_hash, role, created_at
		 FROM users ORDER BY created_at ASC, username ASC`,
	)
	if err != nil {
		return nil, fmt.Errorf("db: list users: %w", err)
	}
	defer rows.Close()

	users := make([]User, 0, 4)
	for rows.Next() {
		var u User
		if err := rows.Scan(&u.ID, &u.Username, &u.PasswordHash, &u.Role, &u.CreatedAt); err != nil {
			return nil, fmt.Errorf("db: scan user: %w", err)
		}
		users = append(users, u)
	}
	return users, rows.Err()
}

// DeleteUser removes a user by id and reports whether a row was deleted.
func (d *DB) DeleteUser(id string) (bool, error) {
	res, err := d.SQL.Exec(`DELETE FROM users WHERE id = ?`, id)
	if err != nil {
		return false, fmt.Errorf("db: delete user: %w", err)
	}
	n, err := res.RowsAffected()
	if err != nil {
		return false, fmt.Errorf("db: delete user rows: %w", err)
	}
	return n > 0, nil
}

// CountAdmins returns how many admins exist, used to protect the last admin.
func (d *DB) CountAdmins() (int, error) {
	var n int
	if err := d.SQL.QueryRow(`SELECT COUNT(*) FROM users WHERE role = 'admin'`).Scan(&n); err != nil {
		return 0, fmt.Errorf("db: count admins: %w", err)
	}
	return n, nil
}
