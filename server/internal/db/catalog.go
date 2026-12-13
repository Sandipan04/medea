package db

import (
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
)

// Subtitle is a sidecar subtitle track belonging to an episode.
type Subtitle struct {
	ID         string `json:"id"`
	Lang       string `json:"lang"`
	Label      string `json:"label"`
	Format     string `json:"format"`
	StorageKey string `json:"storageKey"`
}

// Episode mirrors the client's EpisodeItem, restricted to the columns the hub
// schema stores.
type Episode struct {
	ID            string     `json:"id"`
	SeasonNumber  int        `json:"seasonNumber"`
	EpisodeNumber int        `json:"episodeNumber"`
	Title         string     `json:"title"`
	Overview      string     `json:"overview"`
	StorageKey    string     `json:"storageKey"`
	FileName      string     `json:"fileName"`
	SizeBytes     int64      `json:"sizeBytes"`
	DurationSec   *int       `json:"durationSec"`
	AirDate       *string    `json:"airDate"`
	StillURL      *string    `json:"stillUrl"`
	RuntimeMin    *int       `json:"runtimeMin"`
	Subtitles     []Subtitle `json:"subtitles"`
	AddedAt       string     `json:"addedAt"`
}

// MediaItem is a movie or series/anime entry. Extra fields (tmdbId, fileName,
// sizeBytes) are accepted from uploaders and echoed as null/default because the
// hub schema keeps the canonical metadata minimal.
type MediaItem struct {
	ID            string     `json:"id"`
	StorageID     string     `json:"storageId,omitempty"`
	LibraryID     string     `json:"libraryId"`
	Type          string     `json:"type"`
	Title         string     `json:"title"`
	OriginalTitle *string    `json:"originalTitle"`
	Overview      string     `json:"overview"`
	Year          *int       `json:"year"`
	Rating        *float64   `json:"rating"`
	Genres        []string   `json:"genres"`
	TMDBID        *int       `json:"tmdbId"`
	AniListID     *int       `json:"anilistId"`
	PosterKey     *string    `json:"posterKey"`
	BackdropKey   *string    `json:"backdropKey"`
	StorageKey    *string    `json:"storageKey"`
	FileName      *string    `json:"fileName"`
	SizeBytes     *int64     `json:"sizeBytes"`
	Subtitles     []Subtitle `json:"subtitles"`
	Episodes      []Episode  `json:"episodes"`
	AddedAt       string     `json:"addedAt"`
	SourceType    string     `json:"sourceType"`
	LocalFilePath *string    `json:"localFilePath"`

	// Populated by the API layer when serializing a catalog response.
	PosterURL   string `json:"posterUrl,omitempty"`
	BackdropURL string `json:"backdropUrl,omitempty"`
}

// Normalize derives a canonical library id and item type from the loosely
// typed uploader payload.
func (m MediaItem) Normalize() (libraryID, itemType string) {
	libraryID = strings.TrimSpace(m.LibraryID)
	switch libraryID {
	case "movie", "movies":
		libraryID = "movies"
	case "series":
		libraryID = "series"
	case "anime":
		libraryID = "anime"
	case "":
		switch strings.TrimSpace(m.Type) {
		case "movie":
			libraryID = "movies"
		case "anime":
			libraryID = "anime"
		default:
			libraryID = "series"
		}
	}

	itemType = strings.TrimSpace(m.Type)
	switch itemType {
	case "movie", "series":
	default:
		if libraryID == "movies" {
			itemType = "movie"
		} else {
			itemType = "series"
		}
	}
	return libraryID, itemType
}

// UpsertMediaItem inserts or updates an item and replaces its episode list in a
// single transaction.
func (d *DB) UpsertMediaItem(item MediaItem) error {
	libraryID, _ := item.Normalize()
	if strings.TrimSpace(item.ID) == "" {
		return fmt.Errorf("db: media item id is required")
	}

	genresJSON, err := marshalSubtitles(item.Genres)
	if err != nil {
		return fmt.Errorf("db: encode genres: %w", err)
	}

	now := NowISO()
	createdAt := item.AddedAt
	if strings.TrimSpace(createdAt) == "" {
		createdAt = now
	}
	createdAt = NormalizeTime(createdAt)

	tx, err := d.SQL.Begin()
	if err != nil {
		return fmt.Errorf("db: begin: %w", err)
	}
	defer tx.Rollback()

	_, err = tx.Exec(
		`INSERT INTO media_items
		    (id, storage_id, library_type, title, original_title, year, overview,
		     poster_key, backdrop_key, genres_json, rating, storage_key, size_bytes, created_at, updated_at)
		 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
		 ON CONFLICT(id) DO UPDATE SET
		    storage_id     = excluded.storage_id,
		    library_type   = excluded.library_type,
		    title          = excluded.title,
		    original_title = excluded.original_title,
		    year           = excluded.year,
		    overview       = excluded.overview,
		    poster_key     = excluded.poster_key,
		    backdrop_key   = excluded.backdrop_key,
		    genres_json    = excluded.genres_json,
		    rating         = excluded.rating,
		    storage_key    = excluded.storage_key,
		    size_bytes     = excluded.size_bytes,
		    updated_at     = excluded.updated_at`,
		item.ID, nullStringPtr(item.StorageID), libraryID, item.Title,
		nullString(item.OriginalTitle), nullInt(item.Year), item.Overview,
		nullString(item.PosterKey), nullString(item.BackdropKey), genresJSON,
		nullFloat(item.Rating), nullString(item.StorageKey), nullInt64(item.SizeBytes), createdAt, now,
	)
	if err != nil {
		return fmt.Errorf("db: upsert media item: %w", err)
	}

	if _, err := tx.Exec(`DELETE FROM episodes WHERE media_item_id = ?`, item.ID); err != nil {
		return fmt.Errorf("db: clear episodes: %w", err)
	}
	for _, ep := range item.Episodes {
		if strings.TrimSpace(ep.ID) == "" {
			continue
		}
		subsJSON, err := marshalSubtitles(ep.Subtitles)
		if err != nil {
			return fmt.Errorf("db: encode subtitles: %w", err)
		}
		if _, err := tx.Exec(
			`INSERT INTO episodes
			    (id, media_item_id, season_number, episode_number, title, overview, storage_key, subtitles_json, duration_sec, size_bytes, air_date, still_url, runtime_min)
			 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
			 ON CONFLICT(id) DO UPDATE SET
			    media_item_id  = excluded.media_item_id,
			    season_number  = excluded.season_number,
			    episode_number = excluded.episode_number,
			    title          = excluded.title,
			    overview       = excluded.overview,
			    storage_key    = excluded.storage_key,
			    subtitles_json = excluded.subtitles_json,
			    duration_sec   = excluded.duration_sec,
			    size_bytes     = excluded.size_bytes,
			    air_date       = excluded.air_date,
			    still_url      = excluded.still_url,
			    runtime_min    = excluded.runtime_min`,
			ep.ID, item.ID, ep.SeasonNumber, ep.EpisodeNumber, ep.Title, ep.Overview,
			ep.StorageKey, subsJSON, nullInt(ep.DurationSec), nullInt64Value(ep.SizeBytes),
			nullString(ep.AirDate), nullString(ep.StillURL), nullInt(ep.RuntimeMin),
		); err != nil {
			return fmt.Errorf("db: upsert episode %s: %w", ep.ID, err)
		}
	}

	if err := tx.Commit(); err != nil {
		return fmt.Errorf("db: commit media item: %w", err)
	}
	return nil
}

// DeleteMediaItem removes an item; episodes cascade.
func (d *DB) DeleteMediaItem(id string) (bool, error) {
	res, err := d.SQL.Exec(`DELETE FROM media_items WHERE id = ?`, id)
	if err != nil {
		return false, fmt.Errorf("db: delete media item: %w", err)
	}
	n, err := res.RowsAffected()
	if err != nil {
		return false, fmt.Errorf("db: delete media item rows: %w", err)
	}
	return n > 0, nil
}

// GetMediaItem returns a single item with its episodes attached.
func (d *DB) GetMediaItem(id string) (*MediaItem, error) {
	row := d.SQL.QueryRow(
		`SELECT id, COALESCE(storage_id, ''), library_type, title, original_title, year,
		        COALESCE(overview, ''), poster_key, backdrop_key, COALESCE(genres_json, ''),
		        rating, storage_key, created_at
		 FROM media_items WHERE id = ?`, id,
	)
	item, err := scanMediaItem(row)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, err
	}

	rows, err := d.SQL.Query(
		`SELECT id, media_item_id, season_number, episode_number, COALESCE(title, ''),
		        COALESCE(overview, ''), storage_key, COALESCE(subtitles_json, ''), duration_sec,
		        air_date, still_url, runtime_min
		 FROM episodes WHERE media_item_id = ?
		 ORDER BY season_number ASC, episode_number ASC, id ASC`, id,
	)
	if err != nil {
		return nil, fmt.Errorf("db: list item episodes: %w", err)
	}
	defer rows.Close()

	for rows.Next() {
		ep, _, scanErr := scanEpisodeRow(rows)
		if scanErr != nil {
			return nil, scanErr
		}
		item.Episodes = append(item.Episodes, ep)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return &item, nil
}

// GetEpisode returns a single episode plus the id of its parent media item.
func (d *DB) GetEpisode(id string) (*Episode, string, error) {
	row := d.SQL.QueryRow(
		`SELECT id, media_item_id, season_number, episode_number, COALESCE(title, ''),
		        COALESCE(overview, ''), storage_key, COALESCE(subtitles_json, ''), duration_sec,
		        air_date, still_url, runtime_min
		 FROM episodes WHERE id = ?`, id,
	)
	ep, mediaID, err := scanEpisodeRow(row)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, "", ErrNotFound
	}
	if err != nil {
		return nil, "", fmt.Errorf("db: scan episode: %w", err)
	}
	return &ep, mediaID, nil
}

// DeleteEpisode removes a single episode and reports whether it existed.
func (d *DB) DeleteEpisode(id string) (bool, error) {
	res, err := d.SQL.Exec(`DELETE FROM episodes WHERE id = ?`, id)
	if err != nil {
		return false, fmt.Errorf("db: delete episode: %w", err)
	}
	n, err := res.RowsAffected()
	if err != nil {
		return false, fmt.Errorf("db: delete episode rows: %w", err)
	}
	return n > 0, nil
}

// ListMediaItems returns every item with its episodes attached.
func (d *DB) ListMediaItems() ([]MediaItem, error) {
	rows, err := d.SQL.Query(
		`SELECT id, COALESCE(storage_id, ''), library_type, title, original_title, year,
		        COALESCE(overview, ''), poster_key, backdrop_key, COALESCE(genres_json, ''),
		        rating, storage_key, created_at
		 FROM media_items
		 ORDER BY created_at DESC, title ASC`,
	)
	if err != nil {
		return nil, fmt.Errorf("db: list media items: %w", err)
	}

	items := make([]MediaItem, 0, 16)
	index := make(map[string]int)
	for rows.Next() {
		item, err := scanMediaItem(rows)
		if err != nil {
			rows.Close()
			return nil, err
		}
		index[item.ID] = len(items)
		items = append(items, item)
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return nil, err
	}
	rows.Close()

	epRows, err := d.SQL.Query(
		`SELECT id, media_item_id, season_number, episode_number, COALESCE(title, ''),
		        COALESCE(overview, ''), storage_key, COALESCE(subtitles_json, ''), duration_sec,
		        air_date, still_url, runtime_min
		 FROM episodes
		 ORDER BY season_number ASC, episode_number ASC, id ASC`,
	)
	if err != nil {
		return nil, fmt.Errorf("db: list episodes: %w", err)
	}
	defer epRows.Close()

	for epRows.Next() {
		ep, mediaID, scanErr := scanEpisodeRow(epRows)
		if scanErr != nil {
			return nil, fmt.Errorf("db: scan episode: %w", scanErr)
		}
		if pos, ok := index[mediaID]; ok {
			items[pos].Episodes = append(items[pos].Episodes, ep)
		}
	}
	return items, epRows.Err()
}

func scanMediaItem(row rowScanner) (MediaItem, error) {
	var (
		item       MediaItem
		original   sql.NullString
		year       sql.NullInt64
		poster     sql.NullString
		backdrop   sql.NullString
		rating     sql.NullFloat64
		storageKey sql.NullString
		genresJSON string
		createdAt  string
	)
	err := row.Scan(
		&item.ID, &item.StorageID, &item.LibraryID, &item.Title, &original,
		&year, &item.Overview, &poster, &backdrop, &genresJSON, &rating,
		&storageKey, &createdAt,
	)
	if err != nil {
		return MediaItem{}, fmt.Errorf("db: scan media item: %w", err)
	}

	if original.Valid {
		item.OriginalTitle = &original.String
	}
	if year.Valid {
		v := int(year.Int64)
		item.Year = &v
	}
	if poster.Valid {
		item.PosterKey = &poster.String
	}
	if backdrop.Valid {
		item.BackdropKey = &backdrop.String
	}
	if rating.Valid {
		item.Rating = &rating.Float64
	}
	if storageKey.Valid {
		item.StorageKey = &storageKey.String
	}
	item.Genres = unmarshalStrings(genresJSON)
	item.AddedAt = createdAt
	item.SourceType = "rawS3"
	if item.LibraryID == "movies" {
		item.Type = "movie"
	} else {
		item.Type = "series"
	}
	if item.Genres == nil {
		item.Genres = []string{}
	}
	item.Subtitles = []Subtitle{}
	item.Episodes = []Episode{}
	return item, nil
}

// scanEpisodeRow decodes an episode row and its parent media item id.
func scanEpisodeRow(row rowScanner) (Episode, string, error) {
	var (
		ep       Episode
		mediaID  string
		subsJSON string
		duration sql.NullInt64
		airDate  sql.NullString
		stillURL sql.NullString
		runtime  sql.NullInt64
	)
	if err := row.Scan(
		&ep.ID, &mediaID, &ep.SeasonNumber, &ep.EpisodeNumber, &ep.Title,
		&ep.Overview, &ep.StorageKey, &subsJSON, &duration,
		&airDate, &stillURL, &runtime,
	); err != nil {
		return Episode{}, "", err
	}
	if duration.Valid {
		v := int(duration.Int64)
		ep.DurationSec = &v
	}
	if airDate.Valid {
		v := airDate.String
		ep.AirDate = &v
	}
	if stillURL.Valid {
		v := stillURL.String
		ep.StillURL = &v
	}
	if runtime.Valid {
		v := int(runtime.Int64)
		ep.RuntimeMin = &v
	}
	ep.Subtitles = unmarshalSubtitles(subsJSON)
	return ep, mediaID, nil
}

func marshalSubtitles[T any](value []T) (string, error) {
	if value == nil {
		return "[]", nil
	}
	data, err := json.Marshal(value)
	if err != nil {
		return "", err
	}
	return string(data), nil
}

func unmarshalSubtitles(raw string) []Subtitle {
	if strings.TrimSpace(raw) == "" {
		return []Subtitle{}
	}
	var subs []Subtitle
	if err := json.Unmarshal([]byte(raw), &subs); err != nil || subs == nil {
		return []Subtitle{}
	}
	return subs
}

func unmarshalStrings(raw string) []string {
	if strings.TrimSpace(raw) == "" {
		return []string{}
	}
	var values []string
	if err := json.Unmarshal([]byte(raw), &values); err != nil || values == nil {
		return []string{}
	}
	return values
}

func nullString(value *string) any {
	if value == nil {
		return nil
	}
	return *value
}

func nullStringPtr(value string) any {
	if strings.TrimSpace(value) == "" {
		return nil
	}
	return value
}

func nullInt(value *int) any {
	if value == nil {
		return nil
	}
	return *value
}

func nullInt64(value *int64) any {
	if value == nil {
		return nil
	}
	return *value
}

// nullInt64Value converts a plain int64 size into a nullable SQL value: zero is
// treated as "unknown" so older payloads keep a NULL size rather than writing 0.
func nullInt64Value(value int64) any {
	if value <= 0 {
		return nil
	}
	return value
}

func nullFloat(value *float64) any {
	if value == nil {
		return nil
	}
	return *value
}
