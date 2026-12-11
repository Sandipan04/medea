# Architecture

Medea is a **stateless client**. There is no application server, no database and
no user accounts. The client talks directly to an S3-compatible object store
(Garage is the reference implementation) and streams media through `libmpv`.

The only persistent state is:

1. The **objects in your bucket** — media, artwork and two small JSON documents.
2. A **local cache** on each device under the app-support directory.
3. Your **credentials**, stored in the platform secure store.

Any device configured with the same bucket and keys sees the same library and
watch progress. Nothing needs to be kept in sync beyond the bucket itself.

---

## Bucket layout

Medea uses **path-style** addressing: every object is addressed as
`<endpoint>/<bucket>/<key>`.

```
<bucket>/
├── meta/
│   ├── catalog.json                 # the whole library (items + libraries)
│   └── progress.json                # watch positions, keyed by movie/episode id
├── assets/
│   ├── posters/<id>.<ext>           # poster art, one per title
│   └── backdrops/<id>.<ext>         # backdrop art, one per title
└── media/
    ├── movies/<id>/<file>           # a movie's video file
    │   └── subs/<lang>_<file>       #   its sidecar subtitles
    └── series/<id>/
        └── s<XX>/
            ├── e<YY>_<file>         # an episode video file
            └── subs/<lang>_<file>   #   its sidecar subtitles
```

Key notes:

- `<id>` is a stable slug/UUID chosen by the uploader (for example
  `dune-part-two-2024` or `severance`).
- Series and anime share the `media/series/...` layout; the library (`series` vs
  `anime`) is recorded in the catalog, not in the path.
- Subtitles are matched to a video by living in a `subs/` sibling directory. The
  player loads them on demand via presigned URLs; it never lets `libmpv` probe
  the network for sidecars (`sub-auto=no`).
- Poster/backdrop extensions follow the source image (`jpg`, `png`, `webp`).

---

## `meta/catalog.json`

The catalog is a single JSON document containing the library list and every
item. It is read on launch and rewritten whenever an upload changes the library.

```json
{
  "version": 1,
  "updatedAt": "2026-12-11T09:30:00Z",
  "libraries": [
    { "id": "movies", "name": "Movies", "type": "movie", "sortOrder": 0 },
    { "id": "series", "name": "Series", "type": "series", "sortOrder": 1 },
    { "id": "anime", "name": "Anime", "type": "anime", "sortOrder": 2 }
  ],
  "items": [
    {
      "id": "dune-part-two-2024",
      "libraryId": "movies",
      "type": "movie",
      "title": "Dune: Part Two",
      "originalTitle": "Dune: Part Two",
      "overview": "Paul Atreides unites with the Fremen…",
      "year": 2024,
      "rating": 8.5,
      "genres": ["Science Fiction", "Adventure"],
      "tmdbId": 693134,
      "anilistId": null,
      "posterKey": "assets/posters/dune-part-two-2024.jpg",
      "backdropKey": "assets/backdrops/dune-part-two-2024.jpg",
      "storageKey": "media/movies/dune-part-two-2024/Dune.Part.Two.2024.mkv",
      "fileName": "Dune.Part.Two.2024.mkv",
      "sizeBytes": 23456789012,
      "subtitles": [
        {
          "id": "en",
          "lang": "en",
          "label": "English (ASS)",
          "format": "ass",
          "storageKey": "media/movies/dune-part-two-2024/subs/en_English.ass"
        }
      ],
      "episodes": [],
      "addedAt": "2026-12-01T12:00:00Z"
    }
  ]
}
```

### Item fields

| Field | Type | Notes |
| --- | --- | --- |
| `id` | string | Stable id, unique across the catalog; also the progress key for movies. |
| `libraryId` | string | `movies`, `series` or `anime`. |
| `type` | string | `movie` or `series` (anime items use `series`). |
| `title` / `originalTitle` | string | Display / original title. |
| `overview` | string | Plot summary. |
| `year` | int? | Release year. |
| `rating` | double? | Normalised score (e.g. TMDB 0–10). |
| `genres` | string[] | Genre labels. |
| `tmdbId` / `anilistId` | int? | Source identifiers when enriched. |
| `posterKey` / `backdropKey` | string? | Object keys for artwork. |
| `storageKey` | string? | Video key — **movies only**. |
| `fileName` / `sizeBytes` | string? / int? | Original file name/size — **movies only**. |
| `subtitles` | SubtitleTrack[] | Movie-level subtitle tracks. |
| `episodes` | EpisodeItem[] | Episodes for series/anime. |
| `addedAt` | string | ISO-8601 timestamp. |

### Episode fields

| Field | Type | Notes |
| --- | --- | --- |
| `id` | string | Unique episode id; **the progress key** for episodes. |
| `seasonNumber` / `episodeNumber` | int | Episode coordinates. |
| `title` | string | Episode title. |
| `overview` | string | Episode summary. |
| `storageKey` | string | Video object key. |
| `fileName` / `sizeBytes` | string / int | Original file name/size. |
| `durationSec` | int? | Duration in seconds, when known. |
| `subtitles` | SubtitleTrack[] | Episode sidecar subtitles. |
| `addedAt` | string | ISO-8601 timestamp. |

### Subtitle track fields

| Field | Type | Notes |
| --- | --- | --- |
| `id` | string | Track id. |
| `lang` | string | ISO language code. |
| `label` | string | Human-readable label. |
| `format` | string | `ass`, `srt` or `vtt`. |
| `storageKey` | string | Object key of the subtitle file. |

---

## `meta/progress.json`

Watch positions are one document, keyed by **movie id** or **episode id**:

```json
{
  "version": 1,
  "entries": {
    "severance-s01e01": {
      "itemId": "severance-s01e01",
      "positionSec": 1830,
      "durationSec": 3420,
      "completed": false,
      "updatedAt": "2026-12-11T09:31:10Z"
    }
  }
}
```

Rules baked into the app:

- `completed` is set when `positionSec / durationSec >= 0.90`.
- A resume prompt is offered only when a record exists, is **not** completed, is
  at least **10 s** in, and is more than **30 s** from the end.
- Writes are coalesced to at most one per **15 s**, and forced on pause and on
  leaving the player. Failures are swallowed, so being offline never interrupts
  playback — progress simply syncs later.
- **Last-writer-wins.** There is no merge: if two devices play the same title
  offline and both sync, the later write replaces the earlier one.

---

## SigV4 request flow

All requests are AWS Signature Version 4 signed in pure Dart
(`app/lib/core/s3/sigv4_signer.dart`), path-style.

```
canonical request =
  METHOD
  /<bucket>/<percent-encoded key>
  <canonical, sorted query string>
  <sorted lowercased headers, "value\n">
  <signed header names, ";">
  <payload SHA-256>
```

1. Signing headers are `host`, `x-amz-content-sha256` and `x-amz-date`.
2. The canonical request is hashed, wrapped in a string-to-sign with the scope
   `<date>/<region>/s3/aws4_request`, then HMAC-chained into a signing key
   (`AWS4<secret>` → date → region → service → `aws4_request`).
3. The result is sent as
   `Authorization: AWS4-HMAC-SHA256 Credential=…, SignedHeaders=…, Signature=…`.
4. The `Host` header is **removed** before the request is handed to
   `package:http`; the runtime sets it and its value is already signed.

### Presigned playback URLs

`libmpv` cannot sign requests, so playback and subtitle sidecars use a
**query-string presigned GET**:

- payload hash is `UNSIGNED-PAYLOAD`, and only `host` is signed;
- default lifetime is **2 hours** (`X-Amz-Expires`);
- `libmpv` streams `<endpoint>/<bucket>/<key>?X-Amz-…&X-Amz-Signature=…`
  directly, so no bytes pass through the app's HTTP client.

Uploads use signed `PUT` (single request up to 16 MiB, multipart above), and
`DELETE` is used to abort failed multipart uploads.

---

## Module layout (`core/` vs `features/`)

```
app/lib/
├── main.dart                 # app root: config load → setup or shell
├── core/
│   ├── config/               # S3Config model + secure-storage repository
│   ├── s3/                   # SigV4 signer + S3 client (path-style)
│   ├── catalog/              # catalog/progress models, repository, controller
│   ├── metadata/             # TMDB + AniList clients
│   ├── player/               # libmpv wrapper, playback target, helpers
│   └── theme/                # dark crimson design tokens
└── features/
    ├── setup/                # first-run / settings screen
    ├── home/                 # hero, Continue Watching, per-library rails
    ├── browse/               # filters, genre chips, sort, search
    ├── details/              # title/episode detail screen
    ├── watch/                # player screen (gestures, shortcuts, mpv)
    └── uploader/             # upload movies / series / anime
```

**Dependency rule:** a feature may import `core/`; features never import another
feature's internal files. Cross-feature navigation (opening details, launching
the player) is coordinated in `main.dart`'s shell via `core/` types such as
`PlaybackTarget`.

`main.dart` keeps a single `S3Client` and `CatalogRepository` for the session
and passes them down; progress state lives in one `ProgressController` so every
screen observes the same in-memory store.

---

## Local cache

Each device caches the last successfully fetched documents and scaled images so
the library opens offline:

- `<appSupportDir>/medea/catalog.json` and `progress.json`;
- `<appSupportDir>/medea/image_cache/<sha256(key)>` for poster/backdrop images.

On a network error the repository falls back to the cache (unless the caller
explicitly forces a refresh and wants the error surfaced). Saves are
cache-through: the remote write happens first, then the local copy is updated.

---

## Low-memory choices that shape the design

- Global image cache capped at **50 MB**
  (`PaintingBinding.imageCache.maximumSizeBytes = 50 << 20`).
- Posters/backdrops are built with `cacheWidth` and lazy builders only.
- `media_kit` is configured with a **64 MiB** demuxer cache, a **16 MiB**
  back-buffer, `sub-auto=no`, and `vaapi-copy` hardware decoding on Linux.
- Uploads stream large files from disk in 16 MiB parts; a file is never fully
  resident in memory.
