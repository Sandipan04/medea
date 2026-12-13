# Architecture

Medea is a **client-first** system. There is no mandatory application server and
no per-stream server work: the Flutter client talks to one or more **media
sources** and streams through `libmpv`.

A source is one of three kinds, and any mix can be connected at once:

| Source kind | Where the truth lives | Who signs S3 |
| --- | --- | --- |
| **Medea Hub Server** | A Go service (`server/`) with SQLite, exposing a REST API | The hub (client gets presigned URLs) |
| **Raw S3** | An S3-compatible bucket (Garage reference) | The client, on-device (SigV4) |
| **Local Folder** | Directories on the device | N/A (file I/O) |

The persistent state is:

1. The **objects / catalog** owned by each source (S3 objects + `catalog.json`,
   or the hub's SQLite database + storage nodes).
2. A **local cache** on each device under the app-support directory.
3. **Credentials** in the platform secure store, and a **source registry** that
   lists every configured endpoint.

Any device configured with the same source sees the same library and watch
progress.

---

## Module layout (`core/` vs `features/`)

```
app/lib/
├── main.dart                 # app root: registry load → setup or shell
├── core/
│   ├── config/               # S3 config, integrations, preferences
│   ├── s3/                   # SigV4 signer + S3 client (path-style) + listing
│   ├── catalog/              # catalog/progress models, repository, controller
│   ├── metadata/             # TMDB + AniList clients, schedule service
│   ├── player/               # libmpv wrapper, playback target, helpers
│   ├── sources/              # source registry/runtime, storage usage, transfers
│   ├── server/               # Medea Hub Server REST client
│   └── theme/                # dark crimson design tokens
└── features/
    ├── setup/                # first-run / settings (sources, integrations)
    ├── home/                 # hero, Continue Watching, per-library rails
    ├── browse/               # filters, genre chips, sort, search
    ├── details/              # title/episode detail + metadata editor
    ├── watch/                # player screen (gestures, shortcuts, mpv)
    ├── uploader/             # upload movies / series / anime
    ├── schedule/             # ±7-day release schedule
    └── storage/              # storage statistics + transfer sheet
```

**Dependency rule:** a feature may import `core/`; features never import another
feature's internal files. `core/` never imports `features/`. Cross-feature
navigation (opening details, launching the player, opening a transfer sheet) is
coordinated in `main.dart`'s shell via `core/` types.

`main.dart` builds a single `SourceRuntime` and `CatalogRepository` for the
session and passes them down; progress state lives in one `ProgressController`
so every screen observes the same in-memory store.

---

## Source registry & runtime

`core/sources/source_registry.dart` defines a serializable list of
`MediaSourceEntry` values (`MedeaServerSource`, `RawS3Source`,
`LocalFolderSource`). Each entry has a stable `id` (stored on catalog items as
`sourceId`), a `label`, an `enabled` toggle and an optional `maxStorageBytes`
quota. The registry is persisted to secure storage and mirrored (without
secrets) to preferences.

`SourceRuntime` resolves live clients from the registry: `s3For(id)`,
`serverFor(id)`, plus the enabled `rawS3Sources` / `serverSources` /
`localSources` lists. The `CatalogAggregator` (`core/sources/catalog_aggregator.dart`)
reads each enabled source and merges items into one catalog, tagging each item
with its `sourceType` and `sourceId`.

---

## Per-item folder layout (v2)

New uploads group **everything for one title** under a single folder so artwork,
subtitles and external audio travel together with the media (which is what makes
whole-item cross-storage transfers possible). Legacy flat `media/…` keys keep
working — the scanner and player always read the key stored on each item.

```
<library>/<slug>/
├── poster.<ext>               # poster art
├── backdrop.<ext>             # backdrop art
├── <file>.mkv                 # the movie's video (movies only)
├── subtitles/<lang>.<ext>     # movie sidecar subtitles
├── audio/<track>.<ext>        # movie external audio (mka/mp3/…)
└── season-<NN>/
    ├── <file>.mkv             # an episode video
    ├── subtitles/e<EE>_<lang>.<ext>
    └── audio/e<EE>_<track>.<ext>
```

- `<library>` is `movies`, `series` or `anime`.
- `<slug>` is a lowercased, dash-joined slug of the title (plus a short base-36
  suffix for item ids).
- Series and anime share the same structure; the library is recorded in the
  catalog, not the path.
- Key helpers live in `features/uploader/upload_paths.dart`; the transfer
  service reproduces the same layout on the destination.

---

## Catalog & progress

A raw-S3 source stores two JSON documents per bucket. A hub source keeps the
same shapes but in SQLite and serves them over REST.

### `meta/catalog.json`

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
      "posterKey": "movies/dune-part-two-2024/poster.jpg",
      "backdropKey": "movies/dune-part-two-2024/backdrop.jpg",
      "storageKey": "movies/dune-part-two-2024/Dune.Part.Two.2024.mkv",
      "fileName": "Dune.Part.Two.2024.mkv",
      "sizeBytes": 23456789012,
      "sourceType": "rawS3",
      "sourceId": "src-abc123",
      "storageId": null,
      "subtitles": [],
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
| `audioTracks` | AudioTrack[] | Movie-level external audio tracks. |
| `episodes` | EpisodeItem[] | Episodes for series/anime. |
| `sourceType` | string | `local`, `rawS3` or `medeaServer`. |
| `sourceId` / `storageId` | string? | Owning source entry id / hub storage node id. |
| `localFilePath` | string? | Absolute path for local items. |
| `addedAt` | string | ISO-8601 timestamp. |

### `meta/progress.json`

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
- **Last-writer-wins.** There is no merge.

---

## SigV4 request flow (raw S3)

All direct bucket requests are AWS Signature Version 4 signed in pure Dart
(`app/lib/core/s3/sigv4_signer.dart`), path-style:
`<endpoint>/<bucket>/<key>`.

1. Signing headers are `host`, `x-amz-content-sha256` and `x-amz-date`.
2. The canonical request is hashed, wrapped in a string-to-sign with scope
   `<date>/<region>/s3/aws4_request`, then HMAC-chained into a signing key.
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

Uploads use signed `PUT` (single request up to 16 MiB, multipart above). Listing
uses `ListObjectsV2`; the client parses each object's `<Size>` so it can total
bytes for quota accounting without downloading anything.

---

## Medea Hub Server API

The optional hub (`server/`) is a Go HTTP service over SQLite. Clients send a
JWT `Authorization: Bearer …` header on authenticated routes.

| Method & path | Auth | Purpose |
| --- | --- | --- |
| `GET /api/health` | none | Liveness; reports `needsSetup`. |
| `POST /api/auth/setup` | none | Create the first admin. |
| `POST /api/auth/login` | none | Return a JWT. |
| `GET /api/auth/me` | user | Current user. |
| `GET /api/catalog` | user | The aggregated catalog. |
| `GET/POST /api/progress` | user | Read/write watch positions. |
| `GET /api/stream-url` | user | Presigned playback URL for a `storageId`+`key`. |
| `GET /api/metadata/search` | user | Proxy TMDB/AniList lookups. |
| `GET /api/storages/stats` | user | Per-storage `usedBytes`, `maxStorageBytes`, `itemCount`, `episodeCount`. |
| `GET/POST/DELETE /api/admin/users` | admin | User management. |
| `GET/POST/DELETE /api/admin/storages` | admin | Storage node management (`max_storage_bytes`). |
| `POST/DELETE /api/catalog/items` | admin | Upsert / delete a catalog item. |
| `POST /api/uploads/presign` | admin | Mint a presigned upload URL. |

The client's `MedeaServerClient` (`core/server/medea_server_client.dart`) wraps
these; `fetchStorageStats()` feeds the storage screens.

---

## Storage usage & quotas

`core/sources/storage_usage.dart` computes a `StorageUsage` per endpoint:

- **Local** — recursive sum of file sizes under the folder.
- **Raw S3** — `S3Client.totalObjectBytes(prefix)`, summing `ListObjectsV2`
  `<Size>` values.
- **Medea Server** — `GET /api/storages/stats`.

Before any upload or transfer, `ensureStorageCapacity` compares
`usedBytes + incomingBytes` against `maxStorageBytes` (when non-null) and throws
`StorageQuotaExceededException` with the available-vs-required figures, so the
operation is blocked **before** bytes move.

---

## Cross-storage transfers

`core/sources/transfer_service.dart` moves a **whole item folder** between any
two writable endpoints. It:

- stages every file through a temporary directory on disk (streaming read →
  write), so a full video is never held in RAM, and always removes the temp tree
  in a `finally` block;
- writes the destination using the per-item folder layout and upserts the item
  metadata on the destination catalog;
- supports **Copy** (keep source) and **Move** (delete source only after every
  file is verified);
- publishes a `ValueNotifier<TransferProgress>` (current file, bytes
  transferred, total bytes, cancel flag);
- enables `WakelockPlus` on Android while a transfer is active.

Because a hub has no per-object delete endpoint, a server-side *move* removes
the source catalog item and relies on server-side object lifecycle rather than a
raw object delete; raw-S3 and local moves delete files directly.

---

## Release schedule

`core/metadata/schedule_service.dart` builds a unified window of **7 days
before through 7 days after today** (15 days total). Each day is fetched from
AniList (anime) and TMDB (movies/series) when the relevant integration token is
present; the `ScheduleScreen` renders a day strip plus that day's airings, and
the details screen shows next/last episode status.

---

## Metadata editor

`features/details/metadata_editor_sheet.dart` opens a dark modal sheet for an
item. It searches TMDB or AniList, lets the user correct title/overview/year/
rating/genres/poster/backdrop, and saves the edited item back through the
catalog layer (`onSave`), which persists to the owning source.

---

## Local cache

Each device caches the last successfully fetched documents and scaled images so
the library opens offline:

- `<appSupportDir>/medea/catalog.json` and `progress.json`;
- `<appSupportDir>/medea/image_cache/<sha256(key)>` for poster/backdrop images.

On a network error the repository falls back to the cache (unless the caller
explicitly forces a refresh). Saves are cache-through: the remote write happens
first, then the local copy is updated.

---

## Low-memory choices that shape the design

- Global image cache capped at **50 MB**
  (`PaintingBinding.imageCache.maximumSizeBytes = 50 << 20`).
- Posters/backdrops are built with `cacheWidth` and lazy builders only.
- `media_kit` is configured with a **64 MiB** demuxer cache, a **16 MiB**
  back-buffer, `sub-auto=no`, and `vaapi-copy` hardware decoding on Linux.
- Uploads stream large files from disk in 16 MiB parts; a file is never fully
  resident in memory.
- Transfers stage through disk, never through RAM.
