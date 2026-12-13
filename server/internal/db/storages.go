package db

import (
	"database/sql"
	"errors"
	"fmt"

	"github.com/Sandipan04/medea/server/internal/s3"
)

// ListStorages returns all registered storage nodes.
func (d *DB) ListStorages() ([]s3.StorageNode, error) {
	rows, err := d.SQL.Query(
		`SELECT id, name, type, endpoint, bucket, region, access_key, secret_key, path_style, max_storage_bytes, created_at
		 FROM storage_nodes ORDER BY created_at ASC, name ASC`,
	)
	if err != nil {
		return nil, fmt.Errorf("db: list storages: %w", err)
	}
	defer rows.Close()

	nodes := make([]s3.StorageNode, 0, 4)
	for rows.Next() {
		node, err := scanStorage(rows)
		if err != nil {
			return nil, err
		}
		nodes = append(nodes, node)
	}
	return nodes, rows.Err()
}

// GetStorage returns a single storage node by id.
func (d *DB) GetStorage(id string) (*s3.StorageNode, error) {
	row := d.SQL.QueryRow(
		`SELECT id, name, type, endpoint, bucket, region, access_key, secret_key, path_style, max_storage_bytes, created_at
		 FROM storage_nodes WHERE id = ?`, id,
	)
	node, err := scanStorage(row)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, err
	}
	return &node, nil
}

// UpsertStorage inserts or replaces a storage node.
func (d *DB) UpsertStorage(node s3.StorageNode) error {
	if node.CreatedAt == "" {
		node.CreatedAt = NowISO()
	}
	if node.Type == "" {
		node.Type = "s3"
	}
	pathStyle := 0
	if node.PathStyle {
		pathStyle = 1
	}
	_, err := d.SQL.Exec(
		`INSERT INTO storage_nodes
		    (id, name, type, endpoint, bucket, region, access_key, secret_key, path_style, max_storage_bytes, created_at)
		 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
		 ON CONFLICT(id) DO UPDATE SET
		    name              = excluded.name,
		    type              = excluded.type,
		    endpoint          = excluded.endpoint,
		    bucket            = excluded.bucket,
		    region            = excluded.region,
		    access_key        = excluded.access_key,
		    secret_key        = excluded.secret_key,
		    path_style        = excluded.path_style,
		    max_storage_bytes = excluded.max_storage_bytes`,
		node.ID, node.Name, node.Type, node.Endpoint, node.Bucket, node.Region,
		node.AccessKey, node.SecretKey, pathStyle, node.MaxStorageBytes, node.CreatedAt,
	)
	if err != nil {
		return fmt.Errorf("db: upsert storage: %w", err)
	}
	return nil
}

// DeleteStorage removes a storage node and reports whether it existed.
func (d *DB) DeleteStorage(id string) (bool, error) {
	res, err := d.SQL.Exec(`DELETE FROM storage_nodes WHERE id = ?`, id)
	if err != nil {
		return false, fmt.Errorf("db: delete storage: %w", err)
	}
	n, err := res.RowsAffected()
	if err != nil {
		return false, fmt.Errorf("db: delete storage rows: %w", err)
	}
	return n > 0, nil
}

// rowScanner is satisfied by both *sql.Row and *sql.Rows.
type rowScanner interface {
	Scan(dest ...any) error
}

func scanStorage(row rowScanner) (s3.StorageNode, error) {
	var (
		node      s3.StorageNode
		pathStyle int
	)
	err := row.Scan(
		&node.ID, &node.Name, &node.Type, &node.Endpoint, &node.Bucket,
		&node.Region, &node.AccessKey, &node.SecretKey, &pathStyle, &node.MaxStorageBytes, &node.CreatedAt,
	)
	if err != nil {
		return s3.StorageNode{}, err
	}
	node.PathStyle = pathStyle != 0
	return node, nil
}
