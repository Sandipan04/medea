package api

import (
	"net/http"

	"github.com/Sandipan04/medea/server/internal/azure"
	"github.com/Sandipan04/medea/server/internal/localfs"
)

// storageStatResponse is a single storage node's usage summary. For object
// stores usedBytes is catalog-accounted (the sum of item and episode sizes
// reported by uploaders); for local disk and Azure Blob it is measured live
// from the filesystem / container listing, falling back to the catalog figure
// if that measurement fails.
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
// screen, restricted to the storage nodes the caller may see.
func (s *Server) handleStorageStats(w http.ResponseWriter, r *http.Request) {
	allowed, unrestricted, err := s.storageAccess(currentUser(r))
	if err != nil {
		writeError(w, http.StatusInternalServerError, "database unavailable")
		return
	}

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
		if !storageAllowed(allowed, unrestricted, node.ID) {
			continue
		}
		stat := stats[node.ID]
		used := stat.UsedBytes
		switch normalizeStorageType(node.Type) {
		case storageTypeLocal:
			if size, err := localfs.DirSize(node.Endpoint); err == nil {
				used = size
			}
		case storageTypeAzure:
			if size, err := azure.ContainerBytes(s.HTTP, node); err == nil {
				used = size
			}
		}
		out = append(out, storageStatResponse{
			StorageID:       node.ID,
			Name:            node.Name,
			Type:            node.Type,
			UsedBytes:       used,
			MaxStorageBytes: node.MaxStorageBytes,
			ItemCount:       stat.ItemCount,
			EpisodeCount:    stat.EpisodeCount,
		})
	}
	writeJSON(w, http.StatusOK, map[string]any{"storages": out})
}
