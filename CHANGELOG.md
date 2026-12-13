# Changelog

All notable changes to Medea are documented here. The format loosely follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[semantic versioning](https://semver.org/).

Medea ships two coordinated pieces: the **Flutter client** (`app/`) for Android
and Linux, and the optional **Medea Hub Server** (`server/`) written in Go.

---

## [2.1.0] - 2026-12-13

### Added
- **Native Local Disk Storage Driver (`medea-server`):** Store and stream media directly from plain per-item folders on the server's filesystem without requiring Garage or S3, using short-lived HMAC-signed stream/upload URLs (`http.ServeContent` with full HTTP `Range` seeking), quota enforcement, and path-traversal protection.
- **Azure Blob Storage Driver (`medea-server`):** Pure-Go Azure Blob Service SAS signer supporting direct-to-blob streaming, `BlockBlob` uploads, object deletion, and container usage stats alongside S3-compatible buckets (Garage, Cloudflare R2, AWS S3, Backblaze B2, OCI Object Storage).
- **Per-User Storage Access Scoping:** Admins can now restrict non-admin server accounts to specific storage nodes (`All Storages` vs. `Selected Storages`), enforced across `/api/catalog`, `/api/stream-url`, and `/api/storages/stats`.
- **In-App Server Admin Panel:** Manage storage nodes (Local Disk, S3 Compatible, Azure Blob) and server user accounts/permissions directly from Settings.
- **Multi-Source Deduplication & Cross-Source Tracks:** Automatically merges duplicate movies and episodes across and within storage endpoints with a variant selector on Details, and fetches subtitles/audio tracks hosted on other connected sources on the fly during playback.
- **Per-Episode Metadata & File Deletion:** Fetch episode stills, air dates, runtimes, and overviews from TMDB/AniList; delete items or individual episodes from Local Folders, Medea Server (admin-only), or Raw S3 (opt-in `allowDelete` toggle).
- **Client Profile Isolation:** Decoupled client-side profiles (with per-profile source filtering and isolated watch progress) from Medea Server login accounts.
- **Smart Pre-Flight TUI Stack Installer (`server/install.sh`):** Detects OS, architecture, running services (`garage`, `caddy`, `nginx`, `cloudflared`, `tailscaled`), and bound ports; defaults to Local Disk storage via `medea-server add-storage`; safely injects `/api/*` into existing Caddyfiles without duplicating site blocks.
- **Comparison Documentation:** Added `docs/COMPARISON.md` and a `README.md` matrix comparing Medea with Jellyfin, Emby, and Kodi.

### Changed
- **Multi-Source Uploader:** Added destination source and storage node selectors to `UploaderScreen`, plus custom presigned upload header forwarding (`x-ms-blob-type` for Azure Blob).
- **Caddyfile Patching:** `server/install.sh` now wraps bare `reverse_proxy` directives in `handle { ... }` when injecting `/api/*` into an existing domain block, with automatic backup and rollback on validation failure.

---

## [2.0.0] — 2026-12-13

The "multi-source" release. Medea is no longer tied to a single S3 bucket:
you can now connect any mix of Medea Hub Servers, raw S3 buckets and local
folders, enforce per-endpoint storage quotas, move media between any two
endpoints, and follow a release schedule — all from one app. Ships a first-class
one-line server installer and a signed release pipeline.

### Added

- **Multi-source registry.** Connect an unlimited number of sources side by side:
  - **Medea Hub Server** — sign in to a server; it mints presigned URLs so the
    client never holds S3 credentials.
  - **Raw S3** — point directly at any S3-compatible bucket (Garage reference),
    with optional multiple credential profiles.
  - **Local Folders** — scan on-device directories recursively for playable
    media; works fully offline.
  Sources can be enabled/disabled at any time without losing their credentials,
  and the catalog aggregates items from every enabled source.
- **Medea Hub Server (`server/`).** A small Go service backed by SQLite that
  provides accounts, JWT auth, per-user roles (admin/user), storage nodes,
  catalog item CRUD, progress sync, metadata search proxying, presigned uploads
  and playback URLs. Static `CGO_ENABLED=0` binaries ship for `amd64` and
  `arm64`.
- **One-line server installer.** Install or upgrade the hub with a single
  command (`server/install.sh`), with a whiptail/dialog/plain TUI that works over
  `curl … -o … && sudo bash …`, automatic arch detection, systemd unit, admin
  bootstrap, optional Caddy HTTPS, and a health check.
- **Multi-cloud storage drivers.** Storage nodes now support three types:
  - **`local` (VM local disk)** — stores files under a base directory using the
    per-item folder layout, with a strict path-traversal guard. Short-lived
    (1 h) HMAC-SHA256 signed tokens serve
    `GET /api/local-stream?token=…` via `http.ServeContent` (full HTTP `Range`
    seeking, no extra RAM) and `PUT /api/local-upload?token=…` streaming
    straight to disk with quota enforcement.
  - **`s3`** — the existing S3-compatible presigned path (unchanged).
  - **`azure_blob`** — pure-Go Azure Blob **service SAS** signer
    (`sv=2022-11-02`, `sp=r|cw|d`, HMAC-SHA256 canonical string-to-sign) wired
    into stream URL, upload presign, delete and stats; the account key is never
    returned by the API.
  `GET /api/stream-url`, `POST /api/uploads/presign`, item/episode `DELETE` and
  `GET /api/storages/stats` all handle the three types (local recursive disk
  size, Azure container listing `<Content-Length>` sum). Schema upgrades use
  safe additive `ALTER TABLE` migrations so existing `s3` rows keep working.
- **Per-user storage access scoping.** New
  `user_storage_access(user_id, storage_id)` table plus a
  `users.restrict_storages` flag (`0` = all storages, `1` = only the allow-list).
  Admins always see every node. Scoping is enforced on `GET /api/catalog`
  (filtered), `GET /api/stream-url` (`403` when forbidden) and
  `GET /api/storages/stats`; admins manage it via
  `PUT /api/admin/users/{id}/storages` or the app's **Server Admin → Users →
  Storage Access** editor.
- **`medea-server add-storage` CLI.** An idempotent subcommand
  (`--type local|s3|azure_blob`, `--endpoint`, `--bucket`, `--region`,
  `--access-key`, `--secret-key`, `--max-gb`) so installs can register storage
  nodes without the web UI.
- **Smart pre-flight TUI installer.** `install.sh` now detects OS/arch, running
  services (`garage`, `caddy`, `nginx`, `cloudflared`, `tailscaled`) and bound
  ports via `ss -tlnp`, auto-suggests a free port when `8080` is taken, and adds
  a **Storage Mode** menu (Local Disk default → `/var/lib/medea/media` owned by
  `medea:medea`, optional GB quota, auto-registered), plus a **Reverse Proxy /
  HTTPS** menu (Caddy inject/validate/rollback with timestamped backup; Nginx
  snippet with `client_max_body_size 0;` and `proxy_buffering off;`; Skip/BYO).
- **Per-endpoint storage quotas.** Every source (Local, Raw S3, Medea Server)
  carries an optional `maxStorageBytes`. Usage is computed per endpoint
  (recursive directory sizes + free disk for local, summed `ListObjectsV2`
  object sizes for S3, `GET /api/storages/stats` for the server) and uploads or
  transfers that would exceed the bound are blocked **before** any bytes move,
  with a clear "available vs required" message.
- **Storage Statistics screen** (Settings → **Storage & Transfers**). One card
  per connected endpoint with a used-vs-limit progress bar (amber above 80%,
  crimson above 95%), Movies/Series/Anime/Episode counts, an Online/Offline
  badge, **Set Limit** (GB input or Unlimited) and **Transfer Media…**.
- **Cross-storage transfers.** A `TransferService` moves a whole item folder
  (video/episodes, sidecar/subfolder subtitles, external audio, poster and
  backdrop) between **any** two writable endpoints — `Local ↔ Raw S3`,
  `Local ↔ Medea Server`, `Raw S3 ↔ Medea Server`, `Raw S3 ↔ Raw S3` — with
  **Copy** (keep source) or **Move** (delete source only after a verified
  transfer), live per-file/byte progress, cancel, disk-staged streaming (never
  buffering a full video in RAM) and a wake-lock on Android. A
  **Transfer to another storage…** action is also available on the details
  screen for single items.
- **Multi-select transfer sheet.** Pick a source, select one or more items,
  choose the destination and Copy/Move, then watch a live progress bar with a
  cancel button.
- **Unified Integrations.** TMDB and OpenSubtitles credentials are now stored
  once, app-wide, and shared by every source instead of being tied to a single
  S3 profile.
- **Release schedule (Schedule tab).** A unified calendar covering **7 days
  before through 7 days after today** (15 days total), populated from AniList
  (anime) and TMDB (movies/series), with per-day airing lists and next/last
  episode status on the details screen.
- **Metadata Editor.** A post-upload / edit sheet to search TMDB or AniList and
  correct title, overview, year, rating, genres, poster and backdrop, then save
  the item back to its source.
- **Per-item folder layout (v2).** New uploads group everything for a title in
  one folder so artwork, subtitles and audio travel with the media:
  - Movies: `movies/<slug>/<file>.mkv`, `poster.jpg`, `backdrop.jpg`,
    `subtitles/<lang>.srt`, `audio/<track>.mka`.
  - Series/Anime: `series|anime/<slug>/poster.jpg`, `backdrop.jpg`, and
    `season-<NN>/` folders holding episode files plus nested `subtitles/` and
    `audio/`.
  Legacy flat `media/…` keys keep working — the scanner and player always read
  the key stored on each catalog item.
- **Comparison guide.** New [`docs/COMPARISON.md`](docs/COMPARISON.md) with an
  architecture/philosophy matrix, per-project pros & cons, and a "When to Choose
  Which" guide for Medea vs. Jellyfin, Emby and Kodi; `README.md` gains a
  "How Medea Compares" summary table.
- **Release engineering.** `packaging/build_release.fish` now builds every v2
  artifact in one run — arm64 + universal APKs, the Arch package, the portable
  Linux tarball, static `medea-server-linux-amd64`/`-arm64` binaries and
  `SHA256SUMS.txt` — into `dist/`.

### Changed

- `app/pubspec.yaml` → `2.0.0+3`; `PKGBUILD` / `PKGBUILD.aur-bin` → `pkgver=2.0.0`;
  `medea-server` version → `2.0.0`.
- The Setup/Settings screen is restructured around **Sources**, **Integrations**
  and **Storage & Transfers** with a compact storage summary card.
- `core/` gains `sources/` (registry, runtime, usage, transfer) and `server/`
  (hub client) modules; a `storage/` feature holds the statistics screen and
  transfer sheet.

### Fixed

- S3 listing now parses object `<Size>` values so quotas can be measured without
  downloading objects.
- Transfer reads on the server resolve the real storage id from the catalog item
  before requesting a stream URL, and Swiftly clean up staging temp files even on
  failure or cancel.

---

## [1.1.0] — 2026-12-09

The player-first polishing release.

### Added

- **VLC-style playback controls.** On Android the volume gesture drives the
  **global media volume** and stays in sync with the hardware buttons; the player
  can be toggled between **auto-rotate, landscape lock and portrait lock** on the
  fly.
- **In-app subtitle downloader.** Search and download subtitles from
  **OpenSubtitles** without leaving the player, or load a local
  `.srt`/`.ass`/`.ssa`/`.vtt` file directly into the running video.
- **Branding.** New logo, desktop entry and launcher wrapper.
- **External `mpv` on Linux.** An **Open in external mpv** button plays the same
  presigned URL through your system `mpv`.

### Changed

- Playback no longer forces landscape on launch; it starts in **Auto Rotate** and
  restores free orientation when you leave the player.

---

## [1.0.0] — 2026-12-05

The initial release: a stateless media client for Arch Linux and Android.

### Added

- **Native `.mkv` + `.ass` playback** via `libmpv` (`media_kit`) — Matroska
  containers, embedded/external subtitles, styled typesetting, multiple audio
  tracks and high-bitrate files, with no server-side transcoding.
- **Stateless S3 backend.** All state is two small JSON documents
  (`meta/catalog.json`, `meta/progress.json`) plus your media objects; point the
  app at any S3-compatible endpoint.
- **Cross-device progress sync.** Playback position is stored in the bucket and
  offered as a resume on any device.
- **TMDB / AniList metadata** and artwork during upload.
- **Built-in uploader** for movies, whole series and anime, with multipart
  streaming uploads that never load a file fully into RAM.
- **Home / Browse / Details / Watch / Upload / Settings** screens with lazy
  builders and a 50 MB image cache.
- **Arch Linux** package (local `PKGBUILD`) and a portable tarball, plus signed
  Android APKs (arm64 + universal).

[2.0.0]: https://github.com/Sandipan04/medea/releases/tag/v2.0.0
[1.1.0]: https://github.com/Sandipan04/medea/releases/tag/v1.1.0
[1.0.0]: https://github.com/Sandipan04/medea/releases/tag/v1.0.0
