package db

import "fmt"

// StorageStat is the aggregated usage of a single storage node as declared by
// the catalog. The hub never proxies video bytes, so usedBytes is derived from
// the sizes uploaders report when they upsert items and episodes; it is a
// catalog-accounted figure rather than a live bucket listing.
type StorageStat struct {
	UsedBytes    int64
	ItemCount    int
	EpisodeCount int
}

// StorageStats returns one StorageStat per storage id found in the catalog.
// Items with no storage assigned are grouped under the empty id and are simply
// ignored by callers that iterate registered nodes.
func (d *DB) StorageStats() (map[string]StorageStat, error) {
	stats := make(map[string]StorageStat)

	itemRows, err := d.SQL.Query(
		`SELECT COALESCE(storage_id, ''), COUNT(*), COALESCE(SUM(size_bytes), 0)
		 FROM media_items
		 GROUP BY COALESCE(storage_id, '')`,
	)
	if err != nil {
		return nil, fmt.Errorf("db: storage stats (items): %w", err)
	}
	for itemRows.Next() {
		var (
			storageID string
			count     int
			bytes     int64
		)
		if err := itemRows.Scan(&storageID, &count, &bytes); err != nil {
			itemRows.Close()
			return nil, fmt.Errorf("db: scan storage stats (items): %w", err)
		}
		stat := stats[storageID]
		stat.ItemCount = count
		stat.UsedBytes += bytes
		stats[storageID] = stat
	}
	if err := itemRows.Err(); err != nil {
		itemRows.Close()
		return nil, fmt.Errorf("db: storage stats (items): %w", err)
	}
	itemRows.Close()

	episodeRows, err := d.SQL.Query(
		`SELECT COALESCE(mi.storage_id, ''), COUNT(*), COALESCE(SUM(e.size_bytes), 0)
		 FROM episodes e
		 JOIN media_items mi ON mi.id = e.media_item_id
		 GROUP BY COALESCE(mi.storage_id, '')`,
	)
	if err != nil {
		return nil, fmt.Errorf("db: storage stats (episodes): %w", err)
	}
	defer episodeRows.Close()

	for episodeRows.Next() {
		var (
			storageID string
			count     int
			bytes     int64
		)
		if err := episodeRows.Scan(&storageID, &count, &bytes); err != nil {
			return nil, fmt.Errorf("db: scan storage stats (episodes): %w", err)
		}
		stat := stats[storageID]
		stat.EpisodeCount = count
		stat.UsedBytes += bytes
		stats[storageID] = stat
	}
	if err := episodeRows.Err(); err != nil {
		return nil, fmt.Errorf("db: storage stats (episodes): %w", err)
	}
	return stats, nil
}
