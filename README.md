<p align="center">
  <img src="docs/medea-logo.png" width="128" alt="Medea logo" />
</p>

<h1 align="center">Medea</h1>

<p align="center"><em>Your media library, minus the heavy server.</em></p>

---

**Medea** is a personal, self-hosted streaming client for your own movie, series
and anime library. Your media lives in an S3-compatible bucket (Garage is the
reference backend); the app is a thin, stateless Flutter client for Android and
Linux that plays everything through `libmpv` and talks to the bucket directly.

No database, no server-side application, no account system. Just a bucket, a
pair of S3 keys, and a fast native player.

---

## Why Medea?

Free-tier cloud VMs — like Oracle Cloud's 1 GB-RAM `E2.1.Micro` — are an
excellent deal: generous block storage, a healthy bandwidth allowance, and a
public IP for the price of a signup. What they are *not* good at is running a
full media server. Jellyfin and Emby want to transcode, index, and hold a
database in memory; on 1 GB of RAM they swap, stutter, or fall over the moment
a second stream starts.

Medea sidesteps the problem entirely. The cloud only ever stores bytes — a
bucket of media, two small JSON documents, and nothing else. All the
intelligence moves to the client: a lightweight native `libmpv` player that
decodes on your phone or desktop, where the CPU and GPU actually live. The
server stays a dumb S3 endpoint; the device does the heavy lifting.

The result is a library that fits comfortably on the smallest free VM you can
rent, streams without server-side transcoding, and plays every format `mpv`
handles — `.mkv`, styled `.ass` typesetting, multiple audio tracks and all.

---

## Features

- **Native `.mkv` + `.ass` playback.** Playback is handled by `libmpv`
  (`media_kit`), so `Matroska` containers, embedded/external `ASS`/`SRT`/`VTT`
  subtitles, styled typesetting, multiple audio tracks and high-bitrate files
  all work the way they do in `mpv` — no transcoding, no browser codec limits.
- **Stateless S3 backend.** All state is two small JSON documents
  (`meta/catalog.json`, `meta/progress.json`) plus your media objects. Point the
  app at any S3-compatible endpoint; nothing else needs to exist.
- **Cross-device progress sync.** Watch on the couch (Android), finish on the
  desktop (Linux) — playback position is stored in the bucket and offered as a
  resume the next time you open the title anywhere.
- **TMDB / AniList metadata.** Fetch titles, overviews, ratings, posters and
  backdrops while uploading; enrich movies/series from TMDB and anime from
  AniList.
- **Built-in uploader.** Add movies, whole series and anime, attach subtitles,
  and pull art — all from inside the app. Large files stream to S3 via multipart
  upload without loading the file into RAM.
- **Low RAM footprint.** Lazy `ListView`/`GridView` builders, a global 50 MB
  image cache, `cacheWidth`-scaled posters, a bounded `libmpv` demuxer cache
  (64 MiB) and hardware decoding configured for `vaapi-copy` on Linux.
- **VLC-style playback controls.** On Android the volume gesture drives the
  **global media volume** and stays in sync with the hardware buttons; the
  player can be toggled between **auto-rotate, landscape lock and portrait
  lock** on the fly.
- **In-app subtitles.** Search and download subtitles from **OpenSubtitles**
  without leaving the player, or load a local `.srt`/`.ass`/`.ssa`/`.vtt` file
  directly into the running video.

---

## Quick Install

### Android

1. Download **`medea-v1.1.0-android-arm64.apk`** from the
   [Releases](https://github.com/YOUR_GITHUB_USER/medea/releases) page.
2. Tap the downloaded file to install. If prompted, allow **Install unknown
   apps** for your browser/file manager.
3. No ADB, USB debugging, or root is required.

> The arm64 APK covers virtually all modern phones and tablets. If your device
> is unusual, use `medea-v1.1.0-android-universal.apk` instead.

### Arch Linux

Install the prebuilt package:

```fish
sudo pacman -U medea-1.1.0-1-x86_64.pkg.tar.zst
```

Then launch **Medea** from your application menu, or run `medea` in a terminal.

**Portable tarball (any Linux, non-pacman):**

```fish
tar -xzf medea-v1.1.0-linux-x86_64.tar.gz
cd medea-v1.1.0-linux-x86_64
sudo ./install.sh
```

The installer places the app in `/opt/medea`, adds `/usr/bin/medea`, the desktop
entry and the icon. Launch it from your app menu or with `medea`.

On Arch, encrypted credential storage needs a running Secret Service daemon
(e.g. `gnome-keyring`) — install it if you want the S3 keys stored securely
rather than re-entered. Native file pickers use `kdialog` or `zenity`; VA-API
decoding on Intel GPUs benefits from `intel-media-driver`.

---

## First-Run Setup

On first launch Medea shows a setup screen. Fill in:

| Field | Notes |
| --- | --- |
| **Endpoint URL** | Base URL of your S3 server, e.g. `https://s3.example.com` (no trailing slash). |
| **Bucket Name** | The bucket that holds your media, e.g. `my-site-bucket`. |
| **Region** | `garage` for Garage deployments (it is signed but ignored semantically). |
| **Access Key ID** | Your S3 key id. |
| **Secret Access Key** | Your S3 secret (obscured). Stored via `flutter_secure_storage`. |
| **TMDB Read Token** *(optional)* | Enables metadata and artwork lookups while uploading. |
| **OpenSubtitles API Key** *(optional)* | Free key from opensubtitles.com/consumers; enables in-app subtitle downloads. |

Press **Test Connection** (it performs a `PUT` → `GET` → presigned URL →
`DELETE` round-trip), then **Save**. Settings are stored in the platform secure
store; on Linux this requires `gnome-keyring` or KWallet via `libsecret`.

New to self-hosting? See **[docs/SERVER_SETUP.md](docs/SERVER_SETUP.md)** to
stand up Garage + Caddy + DuckDNS on a free-tier cloud VM in about 20 minutes.

---

## Documentation

| Guide | What it covers |
| --- | --- |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Stateless S3 layout, `catalog.json` / `progress.json` schemas, SigV4 flow, `core/` vs `features/` module design. |
| [docs/SERVER_SETUP.md](docs/SERVER_SETUP.md) | Garage S3 + Caddy HTTPS + DuckDNS on an Oracle Cloud E2.1.Micro VM, bucket and key creation. |
| [docs/USAGE.md](docs/USAGE.md) | Desktop keyboard shortcuts, mobile gestures, uploading media, external `mpv`. |
| [docs/BUILDING.md](docs/BUILDING.md) | Building from source on Arch Linux + Android SDK, and release signing. |

---

## Architecture at a Glance

```mermaid
flowchart TD
    subgraph Client
        UI["Flutter UI (core + features)"]
        MPV[libmpv / media_kit]
        STORE[flutter_secure_storage]
    end
    subgraph Bucket[S3 bucket]
        CAT[meta/catalog.json]
        PROG[meta/progress.json]
        MEDIA[media/...]
        ART[assets/...]
    end
    UI -- SigV4 REST --> Bucket
    UI -- presigned URL --> MPV
    UI -- credentials --> STORE
```

- **`app/lib/core/`** — shared infrastructure: `config`, `s3` (pure-Dart SigV4
  signer + client), `catalog` (models + repository), `metadata` (TMDB/AniList),
  `player` (`libmpv` wrapper), `theme`.
- **`app/lib/features/`** — user-facing screens: `setup`, `home`, `browse`,
  `details`, `watch`, `uploader`.
- Dependencies flow one way: features may import `core/`, never another feature.

Everything on the wire is **AWS Signature V4** against a path-style endpoint:
`<endpoint>/<bucket>/<key>`. Video and subtitle files are streamed by `libmpv`
through short-lived **presigned GET URLs**, so playback never proxies bytes
through the app's own networking layer.

---

## Building from Source

Requirements: Flutter (with Linux desktop support), CMake/Ninja/GTK3, and the
Android SDK for APKs. On Arch Linux:

```fish
sudo pacman -S --needed base-devel cmake ninja gtk3 mpv libsecret
cd ~/My_Codes/medea/app; and flutter pub get
flutter build linux --release
flutter build apk --release --split-per-abi
```

To produce every release artifact (Linux tarball, Arch package, Android APKs and
`SHA256SUMS.txt`) in one shot:

```fish
cd ~/My_Codes/medea/packaging; and ./build_release.fish
```

See **[docs/BUILDING.md](docs/BUILDING.md)** for Android SDK setup and the
optional release signing configuration.

---

## License

Medea is released under the **GNU Affero General Public License v3.0**
(AGPL-3.0). See [LICENSE](LICENSE) for the full text.

> The maintainer may relicense future versions; AGPL-3.0 was chosen as a
> strong-copyleft default for a client that talks to a network service.

## Disclaimer

Medea is a personal media client. It ships no content, no backend, and no
credentials. You are responsible for the media you store and for complying with
the laws and rights applicable to it in your jurisdiction.
