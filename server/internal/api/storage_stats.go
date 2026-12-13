package api

import "net/http"

// storageStatResponse is a single storage node's usage summary. usedBytes is
// catalog-accounted (the sum of item and episode sizes reported by uploaders),
// not a live listing of the backing bucket.
type storageStatResponse struct {
	StorageID       string `json:"storageId"`
	Name            string `json:"name"`
	Type            string `json:"type"`
	UsedBytes       int64  `json:"usedBytes"`
	MaxStorageBytes *int64 `json:"maxStorageBytes,omitempty"`
	ItemCount       int    `json:"itemCount"`
	EpisodeCount    int    `json:"episodeCount"`
}

// handleStorageStats returns per-storage usage for the Storage & Transfers
// screen. It is available to any authenticated user, unlike the admin-only
// storage configuration endpoints.
func (s *Server) handleStorageStats(w http.ResponseWriter, r *http.Request) {
	nodes, err := s.DB.ListStorages()
	if err != nil {
		writeError(w, http.StatusInternalServerError, "could not load storages")
		return
	}
	stats, err := s.DB.StorageStats()
	if err != nil {
		writeError(w, http.StatusInternalServerError, "could not compute storage stats")
		return
	}

	out := make([]storageStatResponse, 0, len(nodes))
	for _, node := range nodes {
		stat := stats[node.ID]
		out = append(out, storageStatResponse{
			StorageID:       node.ID,
			Name:            node.Name,
			Type:            node.Type,
			UsedBytes:       stat.UsedBytes,
			MaxStorageBytes: node.MaxStorageBytes,
			ItemCount:       stat.ItemCount,
			EpisodeCount:    stat.EpisodeCount,
		})
	}
	writeJSON(w, http.StatusOK, map[string]any{"storages": out})
}
