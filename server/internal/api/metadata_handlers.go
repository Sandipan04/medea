package api

import (
	"net/http"
	"strings"

	"github.com/Sandipan04/medea/server/internal/metadata"
)

// handleMetadataSearch proxies a search to TMDB (movie/tv) or AniList (anime)
// so clients never store third-party API tokens.
func (s *Server) handleMetadataSearch(w http.ResponseWriter, r *http.Request) {
	query := strings.TrimSpace(r.URL.Query().Get("query"))
	mediaType := strings.ToLower(strings.TrimSpace(r.URL.Query().Get("type")))
	if query == "" {
		writeError(w, http.StatusBadRequest, "query is required")
		return
	}

	ctx := r.Context()
	var (
		results []metadata.Result
		err     error
	)

	switch mediaType {
	case "", "movie", "tv":
		if s.TMDBToken == "" {
			writeError(w, http.StatusServiceUnavailable, "TMDB is not configured on this server")
			return
		}
		results, err = metadata.SearchTMDB(ctx, s.HTTP, s.TMDBToken, query, mediaType == "tv")
	case "anime":
		results, err = metadata.SearchAniList(ctx, s.HTTP, query)
	default:
		writeError(w, http.StatusBadRequest, "type must be movie, tv or anime")
		return
	}

	if err != nil {
		writeError(w, http.StatusBadGateway, "metadata provider error")
		return
	}
	if results == nil {
		results = []metadata.Result{}
	}
	writeJSON(w, http.StatusOK, map[string]any{"results": results})
}
