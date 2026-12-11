# Usage

Medea has four destinations — **Home**, **Browse**, **Upload** and **Settings** —
reachable from the left rail on wide screens or the bottom bar on phones.

---

## Home

- **Spotlight hero** — a featured title with a backdrop and resume/play action.
- **Continue Watching** — titles you have started but not finished, resuming
  where you left off.
- **Per-library rails** — Movies, Series and Anime rows, lazily built.

The refresh button (rail/AppBar) reloads `catalog.json` and `progress.json` from
the bucket, so changes made on another device appear immediately.

---

## Browse

- **Library filter:** All / Movies / Series / Anime.
- **Genre chips** for quick narrowing.
- **Sort:** Recently Added, Title A–Z, Highest Rated, Year Newest.
- **Text search** across titles.

Everything uses lazy `GridView`/`ListView` builders and `cacheWidth`-scaled
posters, so large libraries stay within the 50 MB image budget.

---

## Player — desktop keyboard shortcuts

While the player is focused:

| Key | Action |
| --- | --- |
| `Space` | Play / pause |
| `←` / `→` | Seek −5 s / +5 s |
| `Shift` + `←` / `→` | Seek −30 s / +30 s |
| `↑` / `↓` | Volume +5 / −5 |
| `M` | Mute / unmute |
| `Esc` | Leave the player (returns to details) |

The overlay also exposes audio-track and subtitle pickers and a playback-speed
menu. Controls auto-hide 3.5 s after interaction while playing; tap or move to
bring them back.

### Open in external `mpv` (Linux)

On Linux the player has an **Open in external mpv** button. It launches your
system `mpv` against the same short-lived presigned URL:

```fish
mpv --hwdec=vaapi --force-media-title=<title> <presigned URL>
```

This requires `mpv` to be installed. Use it when you want mpv's full feature set
(there is no bundled UI in that window). Opening external mpv does not play from
the app's position unless you seek manually.

---

## Player — mobile gestures

While the video is displayed:

| Gesture | Where | Action |
| --- | --- | --- |
| Double-tap | Left third | Jump back 10 s |
| Double-tap | Right third | Jump forward 10 s |
| Double-tap | Center | Play / pause |
| Vertical drag | Right half | Volume |
| Vertical drag | Left half | App brightness (mobile only) |
| Horizontal drag | Anywhere | Scrub preview; seek is applied on release |
| Single tap | Anywhere | Show / hide controls |

A brief on-screen badge confirms each gesture (`-10s`, `+10s`, `Volume 42%`,
`Brightness 60%`, and so on). The left-half brightness gesture adjusts Medea's
**application** brightness, not the system slider, and resets when you leave the
player.

On Android, the right-half volume gesture drives the **global media volume**
(0–100%) rather than an app-internal level: the on-screen badge stays in sync
with the hardware volume buttons, and Android's own volume slider is suppressed
while you drag so only Medea's translucent HUD is shown. The internal player
volume is pinned to 100% so the system level is the single attenuation stage and
audio is never double-attenuated.

### Orientation & rotation lock (mobile)

The overlay's **orientation button** cycles through three modes and flashes a
badge as it changes:

| Mode | Icon | Behaviour |
| --- | --- | --- |
| **Auto Rotate** | `screen_rotation` | Follow the device sensors (all orientations). |
| **Landscape Locked** | `stay_current_landscape` | Pin to landscape left/right. |
| **Portrait Locked** | `stay_current_portrait` | Pin to portrait up. |

The player no longer forces landscape on launch; it starts in **Auto Rotate**.
Leaving the player restores free orientation and edge-to-edge system UI.

### Subtitles (download & local files)

Open the **Subtitles** picker in the player overlay for two VLC-style actions:

- **Load subtitle file…** — pick a local `.srt`, `.ass`, `.ssa` or `.vtt` file;
it loads into the running video immediately.
- **Download subtitles…** — search **OpenSubtitles** from inside the player.
  The dialog is pre-filled with the title (and season/episode for series), lets
you choose a language (`en`, `hi`, `bn`, `ja`, `es`, `fr`), and shows results
  with filename, language, download count and a **HI** (hearing-impaired) badge.
  Tapping a result downloads it into a per-title cache folder under the app's
  support directory and loads it into the player.

Downloading requires a free **OpenSubtitles API key**, entered in Settings
(*OpenSubtitles API Key*, `opensubtitles.com/consumers`). If the key is blank,
Medea explains where to add one instead of failing silently.

---

## Resume & cross-device progress

- Progress is saved per **movie id** or per **episode id**.
- A title is marked **completed** at 90% watched.
- You are offered a resume only if you are at least 10 s in and more than 30 s
  from the end; otherwise playback starts from the beginning.
- Position syncs to `meta/progress.json` at most every 15 s, and immediately on
  pause and when leaving the player, so another device picks it up on refresh.
- Progress is **last-writer-wins**: playing the same title offline on two devices
  means the later sync wins. Playback is never blocked when offline — writes are
  retried on the next opportunity.

---

## Uploading media

Open **Upload**. Two modes:

- **New title** — add a movie, series or anime.
- **Add episode** — append an episode to an existing series/anime.

Fields include the title, year, rating, genres and overview, with optional
enrichment:

- **TMDB** — search movies/series and pull metadata and artwork (requires a
  TMDB *read token* set in Settings).
- **AniList** — search anime and pull metadata.
- **Poster/backdrop** — fetched from a URL or set manually.

Supported files:

| Kind | Extensions |
| --- | --- |
| Video | `mkv`, `mp4`, `webm`, `mov` |
| Subtitles | `ass`, `srt`, `vtt` |

Upload behaviour:

- Files up to **16 MiB** are sent in a single signed `PUT`.
- Larger files use **multipart upload**, streamed from disk in 16 MiB parts, so
  the file is never fully loaded into memory.
- A progress indicator tracks bytes sent. If an upload fails, the incomplete
  multipart upload is aborted.
- When the upload finishes, `meta/catalog.json` is rewritten so the new title is
  immediately visible on every device after a refresh.

On Linux, file selection uses native pickers via `file_picker`; install
`kdialog` (KDE) or `zenity` (GNOME/other) as the optdepends suggest.

---

## Settings

The Setup/Settings screen shows the same fields as first-run setup. You can view
and change the endpoint, bucket, region, keys, TMDB token and OpenSubtitles API
key, run **Test Connection**, and save. Saved credentials live in the platform
secure store (`flutter_secure_storage`); on Linux this needs `gnome-keyring` or
KWallet via `libsecret`.
