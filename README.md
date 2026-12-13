<p align="center">
  <img src="docs/medea-logo.png" width="128" alt="Medea logo" />
</p>

<h1 align="center">Medea</h1>

<p align="center"><em>Your media library, minus the heavy server.</em></p>

---

**Medea** is a personal, self-hosted streaming client for your own movie, series
and anime library on **Android** and **Linux**. It is a thin, stateless Flutter
client that plays everything through `libmpv` and streams straight from where
your media already lives.

Connect **any mix of sources** at once:

- **Medea Hub Server** — a small Go service that holds your accounts, catalog and
  storage nodes, and hands out short-lived presigned URLs so the client never
  touches S3 keys. Best when you want a login and multi-device library without
  storing cloud credentials on every device.
- **Raw S3** — point directly at any S3-compatible bucket (Garage is the
  reference backend) and sign requests on-device.
- **Local Folders** — scan directories on the device itself; works fully
  offline.

No transcoding, no database in the client, no per-stream server work. A bucket
(or a hub, or a folder), a fast native player, and nothing else.

---

## Why Medea?

Free-tier cloud VMs — like Oracle Cloud's 1 GB-RAM `E2.1.Micro` — are an
excellent deal: generous block storage, a healthy bandwidth allowance, and a
public IP for the price of a signup. What they are *not* good at is running a
full media server. Jellyfin and Emby want to transcode, index, and hold a
database in memory; on 1 GB of RAM they swap, stutter, or fall over the moment
a second stream starts.

Medea sidesteps the problem entirely. The cloud only ever stores bytes — a
bucket of media, a couple of small JSON documents (or a tiny SQLite file if you
run the hub), and nothing else. All the intelligence moves to the client: a
lightweight native `libmpv` player that decodes on your phone or desktop, where
the CPU and GPU actually live. The server stays a dumb object endpoint; the
device does the heavy lifting.

The result is a library that fits comfortably on the smallest free VM you can
rent, streams without server-side transcoding, and plays every format `mpv`
handles — `.mkv`, styled `.ass` typesetting, multiple audio tracks and all.

---

## Features

- **Native `.mkv` + `.ass` playback.** Playback is handled by `libmpv`
  (`media_kit`), so `Matroska` containers, embedded/external `ASS`/`SRT`/`VTT`
  subtitles, styled typesetting, multiple audio tracks and high-bitrate files
  all work the way they do in `mpv` — no transcoding, no browser codec limits.
- **Multi-source library.** Connect Medea Hub Servers, raw S3 buckets and local
  folders side by side; enable or disable each at any time. The catalog
  aggregates items from every enabled source.
- **Per-endpoint storage quotas.** Give each endpoint an optional storage limit.
  The app tracks used space (directory sizes, S3 object sizes, or
  `GET /api/storages/stats`) and **blocks uploads or transfers that would exceed
  the bound** before any bytes move, with a clear available-vs-required message.
- **Storage Statistics & cross-storage transfers.** A **Storage & Transfers**
  screen shows one card per endpoint (usage bar, counts, online/offline), lets
  you set limits, and moves whole item folders between **any two writable
  endpoints** with Copy or Move, live progress and cancel.
- **Cross-device progress sync.** Watch on the couch (Android), finish on the
  desktop (Linux) — playback position is stored with the library and offered as
  a resume the next time you open the title anywhere.
- **Release schedule.** A Schedule tab spanning **7 days before through 7 days
  after today**, populated from AniList (anime) and TMDB (movies/series), with
  next/last episode status on the details screen.
- **Metadata Editor.** Search TMDB or AniList and correct title, overview, year,
  rating, genres, poster and backdrop after adding a title.
- **Built-in uploader.** Add movies, whole series and anime, attach subtitles
  and external audio, and pull art — all from inside the app. Large files stream
  to S3 via multipart upload without loading the file into RAM.
- **One-line hub installer.** Stand up the optional Medea Hub Server on a fresh
  VM with a single `curl … | sudo bash`-style command and an interactive TUI.
- **Low RAM footprint.** Lazy `ListView`/`GridView` builders, a global 50 MB
  image cache, `cacheWidth`-scaled posters, a bounded `libmpv` demuxer cache
  (64 MiB) and hardware decoding configured for `vaapi-copy` on Linux.

---

## How Medea Compares

Medea is not a Jellyfin/Emby replacement — it targets a different constraint:
**tiny hosts, direct-play, and media that already lives in the cloud.**

| | **Medea** | **Jellyfin** | **Emby** | **Kodi** |
| --- | --- | --- | --- | --- |
| **Model** | Hybrid: serverless **or** tiny Go control plane | Server–client | Server–client | Standalone player |
| **License / price** | AGPL-3.0, no paywall | GPL-2.0, free | Closed core; Premiere key | GPL-2.0, free |
| **Idle RAM** | **~20 MB** (hub); fits a 1 GB VM | 2–4 GB recommended | Heavy | Local host |
| **Storage** | Plain folders + **S3/Azure** presigned | Local/network | Local/network | Local files |
| **Transcoding** | **None** — direct-play `libmpv` | Yes (hw + sw) | Yes (Premiere for hw) | Local decode |
| **Best for** | Low-RAM VPS, multi-cloud, direct-play | Free full server, DVR | Polished TV/console apps | 10-foot HTPC |

Read the full write-up — architecture matrix, honest pros/cons for each, and a
**When to Choose Which** guide — in **[docs/COMPARISON.md](docs/COMPARISON.md)**.

---

## Quick Install

### Android

1. Download **`medea-v2.0.0-android-arm64.apk`** from the
   [Releases](https://github.com/Sandipan04/medea/releases) page.
2. Tap the downloaded file to install. If prompted, allow **Install unknown
   apps** for your browser/file manager.
3. No ADB, USB debugging, or root is required.

> The arm64 APK covers virtually all modern phones and tablets. If your device
> is unusual, use `medea-v2.0.0-android-universal.apk` instead.

### Arch Linux

Install the prebuilt package:

```fish
sudo pacman -U medea-2.0.0-1-x86_64.pkg.tar.zst
```

Then launch **Medea** from your application menu, or run `medea` in a terminal.

**Portable tarball (any Linux, non-pacman):**

```fish
tar -xzf medea-v2.0.0-linux-x86_64.tar.gz
cd medea-v2.0.0-linux-x86_64
sudo ./install.sh
```

The installer places the app in `/opt/medea`, adds `/usr/bin/medea`, the desktop
entry and the icon. Launch it from your app menu or with `medea`.

On Arch, encrypted credential storage needs a running Secret Service daemon
(e.g. `gnome-keyring`) — install it if you want credentials stored securely
rather than re-entered. Native file pickers use `kdialog` or `zenity`; VA-API
decoding on Intel GPUs benefits from `intel-media-driver`.

---

## Medea Hub Server (optional)

The hub is optional — the app works directly against S3 or local folders. When
you want accounts, a shared catalog and server-side presigned URLs, install it
on any Linux VM with one command:

```bash
curl -fsSL https://raw.githubusercontent.com/Sandipan04/medea/main/server/install.sh -o /tmp/medea-install.sh && sudo bash /tmp/medea-install.sh
```

The interactive TUI installs the matching release binary
(`medea-server-linux-amd64` / `-arm64`, or builds from source when Go is
available), writes a systemd unit, bootstraps an admin account, optionally wires
Caddy for HTTPS, and runs a health check. See
**[docs/SERVER_SETUP.md](docs/SERVER_SETUP.md)** for the full walkthrough.

---

## First-Run Setup

Medea opens on a **Sources** screen. Add one or more sources:

| Source | Fields |
| --- | --- |
| **Medea Hub Server** | Server URL, username and password (sign in). The server mints presigned URLs; no S3 keys are stored on the device. |
| **Raw S3** | Endpoint URL, bucket, region (`garage` for Garage), access key id, secret access key. Signed on-device. |
| **Local Folders** | One or more directory paths scanned recursively for media. |

Then open **Integrations** and add the optional, app-wide keys:

| Field | Notes |
| --- | --- |
| **TMDB Read Token** *(optional)* | Enables metadata, artwork and release scheduling for movies/series. |
| **OpenSubtitles API Key** *(optional)* | Enables in-app subtitle downloads. |

Credentials live in the platform secure store (`flutter_secure_storage`); on
Linux this requires `gnome-keyring` or KWallet via `libsecret`. Each source can
be given an optional **storage limit** under **Settings → Storage &
Transfers**.

New to self-hosting? See **[docs/SERVER_SETUP.md](docs/SERVER_SETUP.md)** to
stand up the hub (or a raw Garage bucket) on a free-tier cloud VM.

---

## Documentation

| Guide | What it covers |
| --- | --- |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Multi-source model, per-item folder layout, `catalog.json` / `progress.json`, SigV4 flow, hub API, `core/` vs `features/` design. |
| [docs/SERVER_SETUP.md](docs/SERVER_SETUP.md) | One-line hub installer, and the manual Garage S3 + Caddy + DuckDNS path on an Oracle Cloud E2.1.Micro VM. |
| [docs/USAGE.md](docs/USAGE.md) | Sources & integrations, uploading, playback shortcuts and gestures, storage quotas, transfers, schedule, metadata editor. |
| [docs/COMPARISON.md](docs/COMPARISON.md) | Honest technical comparison of Medea vs. Jellyfin, Emby and Kodi, plus a "When to Choose Which" guide. |
| [docs/BUILDING.md](docs/BUILDING.md) | Building from source on Arch Linux + Android SDK, release signing, and the one-command release builder. |
| [CHANGELOG.md](CHANGELOG.md) | Release history: v1.0.0 → v1.1.0 → v2.0.0. |

---

## Architecture at a Glance

```mermaid
flowchart TD
    subgraph Client
        UI["Flutter UI (core + features)"]
        MPV[libmpv / media_kit]
        STORE[flutter_secure_storage]
        REG[Source registry + runtime]
    end
    subgraph Sources
        HUB["Medea Hub Server (Go + SQLite)"]
        S3[("Raw S3 bucket")]
        LOCAL[("Local folders")]
    end
    UI --> REG
    REG -- presigned URL --> MPV
    REG -- REST --> HUB
    REG -- SigV4 --> S3
    REG -- file I/O --> LOCAL
    UI -- credentials --> STORE
    HUB --> S3
```

- **`app/lib/core/`** — shared infrastructure: `config`, `s3` (pure-Dart SigV4
  signer + client), `catalog` (models + repository), `metadata` (TMDB/AniList/
  schedule), `player` (`libmpv` wrapper), `sources` (registry, runtime, usage,
  transfers), `server` (hub client), `theme`.
- **`app/lib/features/`** — user-facing screens: `setup`, `home`, `browse`,
  `details`, `watch`, `uploader`, `schedule`, `storage`.
- **`server/`** — the optional Medea Hub Server: Go HTTP API, SQLite storage,
  JWT auth, storage nodes and presigned URL minting.
- Dependencies flow one way: features may import `core/`, never another feature.

---

## Building from Source

Requirements: Flutter (with Linux desktop support), CMake/Ninja/GTK3, the
Android SDK for APKs, and Go for the hub server. On Arch Linux:

```fish
sudo pacman -S --needed base-devel cmake ninja gtk3 mpv libsecret go
cd ~/My_Codes/medea/app; and flutter pub get
flutter build linux --release
flutter build apk --release --split-per-abi
```

To produce every release artifact in one shot (Linux tarball, Arch package,
Android APKs, static server binaries and `SHA256SUMS.txt`):

```fish
cd ~/My_Codes/medea/packaging; and ./build_release.fish
```

See **[docs/BUILDING.md](docs/BUILDING.md)** for Android SDK setup, the optional
release signing configuration, and the release pipeline.

---

## License

Medea is released under the **GNU Affero General Public License v3.0**
(AGPL-3.0). See [LICENSE](LICENSE) for the full text.

> The maintainer may relicense future versions; AGPL-3.0 was chosen as a
> strong-copyleft default for a client that talks to a network service.

## Disclaimer

Medea is a personal media client. It ships no content and no credentials. You are
responsible for the media you store and for complying with the laws and rights
applicable to it in your jurisdiction.
