package api

import (
	"net/http"
	"strings"

	"github.com/Sandipan04/medea/server/internal/db"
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
// signing.
func (s *Server) handleCatalog(w http.ResponseWriter, r *http.Request) {
	items, err := s.DB.ListMediaItems()
	if err != nil {
		writeError(w, http.StatusInternalServerError, "could not load catalog")
		return
	}

	nodes := map[string]s3.StorageNode{}
	if storages, err := s.DB.ListStorages(); err == nil {
		for _, node := range storages {
			nodes[node.ID] = node
		}
	}

	for i := range items {
		item := &items[i]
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
	}

	writeJSON(w, http.StatusOK, catalogResponse{
		Version:   1,
		UpdatedAt: db.NowISO(),
		Libraries: defaultLibraries,
		Items:     items,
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

// handleDeleteItem removes an item (episodes cascade).
func (s *Server) handleDeleteItem(w http.ResponseWriter, r *http.Request) {
	id := strings.TrimSpace(r.PathValue("id"))
	if id == "" {
		writeError(w, http.StatusBadRequest, "item id is required")
		return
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
