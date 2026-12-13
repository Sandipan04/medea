package api

import (
	"fmt"
	"net/http"
	"strings"

	"github.com/Sandipan04/medea/server/internal/azure"
	"github.com/Sandipan04/medea/server/internal/db"
	"github.com/Sandipan04/medea/server/internal/localfs"
	"github.com/Sandipan04/medea/server/internal/s3"
)

type library struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	Type      string `json:"type"`
	SortOrder int    `json:"sortOrder"`
}

var defaultLibraries = []library{
	{ID: "movies", Name: "Movies", Type: "movie", SortOrder: 0},
	{ID: "series", Name: "Series", Type: "series", SortOrder: 1},
	{ID: "anime", Name: "Anime", Type: "anime", SortOrder: 2},
}

type catalogResponse struct {
	Version   int            `json:"version"`
	UpdatedAt string         `json:"updatedAt"`
	Libraries []library      `json:"libraries"`
	Items     []db.MediaItem `json:"items"`
}

// handleCatalog returns the whole catalog in the client's MediaCatalog shape,
// enriched with presigned image URLs so posters load without client-side S3
// signing. Items belonging to storage nodes the caller may not see are omitted.
func (s *Server) handleCatalog(w http.ResponseWriter, r *http.Request) {
	items, err := s.DB.ListMediaItems()
	if err != nil {
		writeError(w, http.StatusInternalServerError, "could not load catalog")
		return
	}

	allowed, unrestricted, err := s.storageAccess(currentUser(r))
	if err != nil {
		writeError(w, http.StatusInternalServerError, "database unavailable")
		return
	}

	nodes := map[string]s3.StorageNode{}
	if storages, err := s.DB.ListStorages(); err == nil {
		for _, node := range storages {
			nodes[node.ID] = node
		}
	}

	filtered := make([]db.MediaItem, 0, len(items))
	for i := range items {
		item := &items[i]
		// Catalog-only items (no storage id) are always visible; items bound to a
		// storage node require the user to have access to that node.
		if !unrestricted && item.StorageID != "" && !storageAllowed(allowed, false, item.StorageID) {
			continue
		}
		if item.PosterKey != nil {
			if url, ok := s.presignImage(nodes, item.StorageID, *item.PosterKey); ok {
				item.PosterURL = url
			}
		}
		if item.BackdropKey != nil {
			if url, ok := s.presignImage(nodes, item.StorageID, *item.BackdropKey); ok {
				item.BackdropURL = url
			}
		}
		filtered = append(filtered, *item)
	}

	writeJSON(w, http.StatusOK, catalogResponse{
		Version:   1,
		UpdatedAt: db.NowISO(),
		Libraries: defaultLibraries,
		Items:     filtered,
	})
}

// handleUpsertItem adds or replaces a movie/series and its episodes.
func (s *Server) handleUpsertItem(w http.ResponseWriter, r *http.Request) {
	var item db.MediaItem
	if err := decodeJSONLoose(w, r, &item); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if strings.TrimSpace(item.ID) == "" {
		writeError(w, http.StatusBadRequest, "item id is required")
		return
	}
	if strings.TrimSpace(item.Title) == "" {
		writeError(w, http.StatusBadRequest, "title is required")
		return
	}
	if err := s.DB.UpsertMediaItem(item); err != nil {
		writeError(w, http.StatusInternalServerError, "could not save item")
		return
	}
	writeJSON(w, http.StatusCreated, map[string]any{"ok": true, "id": item.ID})
}

// handleDeleteItem removes an item (episodes cascade). When ?deleteFiles=true
// the associated S3 objects are removed from the item's storage node before the
// SQLite rows are deleted.
func (s *Server) handleDeleteItem(w http.ResponseWriter, r *http.Request) {
	id := strings.TrimSpace(r.PathValue("id"))
	if id == "" {
		writeError(w, http.StatusBadRequest, "item id is required")
		return
	}

	if queryBool(r, "deleteFiles") {
		item, err := s.DB.GetMediaItem(id)
		if err != nil {
			if isNotFound(err) {
				writeError(w, http.StatusNotFound, "item not found")
				return
			}
			writeError(w, http.StatusInternalServerError, "could not load item")
			return
		}
		if err := s.deleteStorageKeys(item.StorageID, itemObjectKeys(item)); err != nil {
			writeError(w, http.StatusBadGateway, err.Error())
			return
		}
	}

	deleted, err := s.DB.DeleteMediaItem(id)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "could not delete item")
		return
	}
	if !deleted {
		writeError(w, http.StatusNotFound, "item not found")
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// handleDeleteEpisode removes a single episode. When ?deleteFiles=true its
// video and sidecar subtitle objects are removed first.
func (s *Server) handleDeleteEpisode(w http.ResponseWriter, r *http.Request) {
	id := strings.TrimSpace(r.PathValue("id"))
	if id == "" {
		writeError(w, http.StatusBadRequest, "episode id is required")
		return
	}

	if queryBool(r, "deleteFiles") {
		ep, mediaID, err := s.DB.GetEpisode(id)
		if err != nil {
			if isNotFound(err) {
				writeError(w, http.StatusNotFound, "episode not found")
				return
			}
			writeError(w, http.StatusInternalServerError, "could not load episode")
			return
		}
		item, err := s.DB.GetMediaItem(mediaID)
		if err != nil {
			writeError(w, http.StatusInternalServerError, "could not load parent item")
			return
		}
		if err := s.deleteStorageKeys(item.StorageID, episodeObjectKeys(ep)); err != nil {
			writeError(w, http.StatusBadGateway, err.Error())
			return
		}
	}

	deleted, err := s.DB.DeleteEpisode(id)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "could not delete episode")
		return
	}
	if !deleted {
		writeError(w, http.StatusNotFound, "episode not found")
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// deleteStorageKeys removes keys from the given storage node. An empty key list
// is a no-op, so catalog-only items can still be deleted without a storage node.
// The driver is chosen from the node type: local deletes files on disk, Azure
// issues DELETE requests, and S3 (the default) uses the injectable deleter.
func (s *Server) deleteStorageKeys(storageID string, keys []string) error {
	if len(keys) == 0 {
		return nil
	}
	storageID = strings.TrimSpace(storageID)
	if storageID == "" {
		return fmt.Errorf("item has no storage node to delete files from")
	}
	node, err := s.DB.GetStorage(storageID)
	if err != nil {
		if isNotFound(err) {
			return fmt.Errorf("storage node %s not found", storageID)
		}
		return fmt.Errorf("could not load storage node")
	}

	switch normalizeStorageType(node.Type) {
	case storageTypeLocal:
		for _, key := range keys {
			if err := localfs.Delete(node.Endpoint, key); err != nil {
				return fmt.Errorf("could not delete %q: %w", key, err)
			}
		}
		return nil
	case storageTypeAzure:
		if err := azure.DeleteObjects(s.HTTP, *node, keys); err != nil {
			return fmt.Errorf("could not delete files: %w", err)
		}
		return nil
	default:
		if s.DeleteObjects == nil {
			return nil
		}
		if err := s.DeleteObjects(*node, keys); err != nil {
			return fmt.Errorf("could not delete files: %w", err)
		}
		return nil
	}
}

// itemObjectKeys collects every S3 key an item owns: poster, backdrop, the main
// video, item-level subtitles, and each episode's video and subtitles.
func itemObjectKeys(item *db.MediaItem) []string {
	keys := addKeyPtr(nil, item.PosterKey)
	keys = addKeyPtr(keys, item.BackdropKey)
	keys = addKeyPtr(keys, item.StorageKey)
	for _, sub := range item.Subtitles {
		keys = addKey(keys, sub.StorageKey)
	}
	for _, ep := range item.Episodes {
		keys = addKey(keys, ep.StorageKey)
		for _, sub := range ep.Subtitles {
			keys = addKey(keys, sub.StorageKey)
		}
	}
	return keys
}

// episodeObjectKeys collects an episode's video and its sidecar subtitles.
func episodeObjectKeys(ep *db.Episode) []string {
	keys := addKey(nil, ep.StorageKey)
	for _, sub := range ep.Subtitles {
		keys = addKey(keys, sub.StorageKey)
	}
	return keys
}

func addKeyPtr(keys []string, key *string) []string {
	if key == nil {
		return keys
	}
	return addKey(keys, *key)
}

// addKey appends a trimmed key, skipping empties and absolute URLs (which are
// external and must never be deleted from the node's bucket).
func addKey(keys []string, key string) []string {
	key = strings.TrimSpace(key)
	if key == "" || strings.HasPrefix(key, "http://") || strings.HasPrefix(key, "https://") {
		return keys
	}
	return append(keys, key)
}

// queryBool interprets common truthy query-string values.
func queryBool(r *http.Request, name string) bool {
	switch strings.ToLower(strings.TrimSpace(r.URL.Query().Get(name))) {
	case "1", "true", "yes", "on":
		return true
	}
	return false
}

func (s *Server) presignImage(nodes map[string]s3.StorageNode, storageID, key string) (string, bool) {
	key = strings.TrimSpace(key)
	if key == "" {
		return "", false
	}
	if strings.HasPrefix(key, "http://") || strings.HasPrefix(key, "https://") {
		return key, true
	}
	node, ok := nodes[storageID]
	if !ok {
		return "", false
	}
	url, err := s3.PresignURL(http.MethodGet, node, key, 3600)
	if err != nil {
		return "", false
	}
	return url, true
}
