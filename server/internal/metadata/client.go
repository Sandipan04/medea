// Package metadata proxies TMDB and AniList searches so clients never need to
// hold third-party API tokens.
package metadata

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
)

// Result is the unified search result shape consumed by the Medea client. It
// matches the client's MetadataSearchResult JSON.
type Result struct {
	Source        string   `json:"source"`
	ExternalID    int      `json:"externalId"`
	Title         string   `json:"title"`
	OriginalTitle *string  `json:"originalTitle"`
	Overview      string   `json:"overview"`
	Year          *int     `json:"year"`
	Rating        *float64 `json:"rating"`
	Genres        []string `json:"genres"`
	PosterURL     *string  `json:"posterUrl"`
	BackdropURL   *string  `json:"backdropUrl"`
}

const (
	tmdbAPIBase   = "https://api.themoviedb.org/3"
	tmdbImageBase = "https://image.tmdb.org/t/p"
	anilistURL    = "https://graphql.anilist.co"
)

var genreNames = map[int]string{
	28: "Action", 12: "Adventure", 16: "Animation", 35: "Comedy",
	80: "Crime", 99: "Documentary", 18: "Drama", 10751: "Family",
	14: "Fantasy", 36: "History", 27: "Horror", 10402: "Music",
	9648: "Mystery", 10749: "Romance", 878: "Science Fiction",
	10770: "TV Movie", 53: "Thriller", 10752: "War", 37: "Western",
	10759: "Action & Adventure", 10762: "Kids", 10763: "News",
	10764: "Reality", 10765: "Sci-Fi & Fantasy", 10766: "Soap",
	10767: "Talk", 10768: "War & Politics",
}

// SearchTMDB searches movies or TV shows using a TMDB v3 read access token.
func SearchTMDB(ctx context.Context, client *http.Client, token, query string, isTV bool) ([]Result, error) {
	query = strings.TrimSpace(query)
	if query == "" {
		return []Result{}, nil
	}
	if token == "" {
		return nil, fmt.Errorf("metadata: TMDB token is not configured")
	}

	endpoint := tmdbAPIBase + "/search/movie"
	if isTV {
		endpoint = tmdbAPIBase + "/search/tv"
	}
	params := url.Values{}
	params.Set("query", query)
	params.Set("language", "en-US")
	params.Set("include_adult", "false")

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint+"?"+params.Encode(), nil)
	if err != nil {
		return nil, fmt.Errorf("metadata: build tmdb request: %w", err)
	}
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Accept", "application/json")

	resp, err := client.Do(req)
	if err != nil {
		return nil, fmt.Errorf("metadata: tmdb request: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		body, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
		return nil, fmt.Errorf("metadata: tmdb status %d: %s", resp.StatusCode, strings.TrimSpace(string(body)))
	}

	var payload tmdbResponse
	if err := json.NewDecoder(resp.Body).Decode(&payload); err != nil {
		return nil, fmt.Errorf("metadata: decode tmdb: %w", err)
	}

	results := make([]Result, 0, len(payload.Results))
	for _, item := range payload.Results {
		title := item.Title
		originalTitle := item.OriginalTitle
		date := item.ReleaseDate
		if isTV {
			title = item.Name
			originalTitle = item.OriginalName
			date = item.FirstAirDate
		}
		genres := make([]string, 0, len(item.GenreIDs))
		for _, id := range item.GenreIDs {
			if name, ok := genreNames[id]; ok {
				genres = append(genres, name)
			}
		}
		results = append(results, Result{
			Source:        "tmdb",
			ExternalID:    item.ID,
			Title:         title,
			OriginalTitle: emptyToNil(originalTitle),
			Overview:      item.Overview,
			Year:          parseYear(date),
			Rating:        item.VoteAverage,
			Genres:        genres,
			PosterURL:     imageURL("w500", item.PosterPath),
			BackdropURL:   imageURL("w1280", item.BackdropPath),
		})
	}
	return results, nil
}

// SearchAniList searches anime. AniList needs no API key.
func SearchAniList(ctx context.Context, client *http.Client, query string) ([]Result, error) {
	query = strings.TrimSpace(query)
	if query == "" {
		return []Result{}, nil
	}

	body, err := json.Marshal(map[string]any{
		"query":     anilistQuery,
		"variables": map[string]any{"search": query},
	})
	if err != nil {
		return nil, fmt.Errorf("metadata: encode anilist: %w", err)
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, anilistURL, bytes.NewReader(body))
	if err != nil {
		return nil, fmt.Errorf("metadata: build anilist request: %w", err)
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json")

	resp, err := client.Do(req)
	if err != nil {
		return nil, fmt.Errorf("metadata: anilist request: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		raw, _ := io.ReadAll(io.LimitReader(resp.Body, 1024))
		return nil, fmt.Errorf("metadata: anilist status %d: %s", resp.StatusCode, strings.TrimSpace(string(raw)))
	}

	var payload anilistResponse
	if err := json.NewDecoder(resp.Body).Decode(&payload); err != nil {
		return nil, fmt.Errorf("metadata: decode anilist: %w", err)
	}
	if len(payload.Errors) > 0 {
		return nil, fmt.Errorf("metadata: anilist error: %s", payload.Errors[0].Message)
	}

	media := payload.Data.Page.Media
	results := make([]Result, 0, len(media))
	for _, item := range media {
		primary := firstNonEmpty(item.Title.Romaji, item.Title.English, item.Title.Native)
		original := firstNonEmpty(item.Title.Native, item.Title.Romaji)
		var rating *float64
		if item.AverageScore != nil {
			normalized := float64(*item.AverageScore) / 10.0
			rating = &normalized
		}
		results = append(results, Result{
			Source:        "anilist",
			ExternalID:    item.ID,
			Title:         primary,
			OriginalTitle: emptyToNilIfEqual(original, primary),
			Overview:      stripHTML(item.Description),
			Year:          item.SeasonYear,
			Rating:        rating,
			Genres:        item.Genres,
			PosterURL:     emptyToNil(item.CoverImage.Large),
			BackdropURL:   emptyToNil(item.BannerImage),
		})
	}
	return results, nil
}

const anilistQuery = `query ($search: String) {
  Page(perPage: 10) {
    media(search: $search, type: ANIME) {
      id
      title { romaji english native }
      description(asHtml: false)
      seasonYear
      averageScore
      genres
      coverImage { large }
      bannerImage
    }
  }
}`

type tmdbResponse struct {
	Results []struct {
		ID            int      `json:"id"`
		Title         string   `json:"title"`
		Name          string   `json:"name"`
		OriginalTitle string   `json:"original_title"`
		OriginalName  string   `json:"original_name"`
		Overview      string   `json:"overview"`
		ReleaseDate   string   `json:"release_date"`
		FirstAirDate  string   `json:"first_air_date"`
		VoteAverage   *float64 `json:"vote_average"`
		GenreIDs      []int    `json:"genre_ids"`
		PosterPath    string   `json:"poster_path"`
		BackdropPath  string   `json:"backdrop_path"`
	} `json:"results"`
}

type anilistResponse struct {
	Data struct {
		Page struct {
			Media []struct {
				ID    int `json:"id"`
				Title struct {
					Romaji  string `json:"romaji"`
					English string `json:"english"`
					Native  string `json:"native"`
				} `json:"title"`
				Description  string   `json:"description"`
				SeasonYear   *int     `json:"seasonYear"`
				AverageScore *int     `json:"averageScore"`
				Genres       []string `json:"genres"`
				CoverImage   struct {
					Large string `json:"large"`
				} `json:"coverImage"`
				BannerImage string `json:"bannerImage"`
			} `json:"media"`
		} `json:"Page"`
	} `json:"data"`
	Errors []struct {
		Message string `json:"message"`
	} `json:"errors"`
}

func imageURL(size, path string) *string {
	path = strings.TrimSpace(path)
	if path == "" {
		return nil
	}
	if !strings.HasPrefix(path, "/") {
		path = "/" + path
	}
	value := tmdbImageBase + "/" + size + path
	return &value
}

func parseYear(date string) *int {
	date = strings.TrimSpace(date)
	if len(date) < 4 {
		return nil
	}
	year, err := jsonNumberInt(date[:4])
	if err != nil {
		return nil
	}
	return &year
}

func jsonNumberInt(raw string) (int, error) {
	var n int
	_, err := fmt.Sscanf(raw, "%d", &n)
	return n, err
}

func emptyToNil(value string) *string {
	value = strings.TrimSpace(value)
	if value == "" || value == "null" {
		return nil
	}
	return &value
}

func emptyToNilIfEqual(original, primary string) *string {
	if strings.TrimSpace(original) == strings.TrimSpace(primary) {
		return nil
	}
	return emptyToNil(original)
}

func firstNonEmpty(values ...string) string {
	for _, value := range values {
		if strings.TrimSpace(value) != "" {
			return value
		}
	}
	return ""
}

// stripHTML removes the tags AniList embeds in descriptions and decodes the few
// entities that show up in practice.
func stripHTML(input string) string {
	if input == "" {
		return ""
	}
	var b strings.Builder
	b.Grow(len(input))
	inTag := false
	for i := 0; i < len(input); i++ {
		c := input[i]
		switch {
		case c == '<':
			inTag = true
		case c == '>':
			inTag = false
			b.WriteByte(' ')
		case !inTag:
			b.WriteByte(c)
		}
	}
	text := b.String()
	replacer := strings.NewReplacer(
		"&amp;", "&",
		"&quot;", "\"",
		"&#039;", "'",
		"&#39;", "'",
		"&lt;", "<",
		"&gt;", ">",
		"&nbsp;", " ",
	)
	text = replacer.Replace(text)
	fields := strings.Fields(text)
	return strings.Join(fields, " ")
}
