# Medea vs. Jellyfin / Emby / Kodi

This is an honest, technical comparison of **Medea**, **Jellyfin**, **Emby** and
**Kodi**. They are not identical categories: Medea and the Emby/Jellyfin servers
are server–client systems, Kodi is a standalone player, and Medea is a *hybrid*
that can run with **no server at all** (raw S3 or local folders) or with an
optional ultra-lightweight Go control plane.

The goal of this page is to help you pick the right tool for your hardware,
bandwidth and habits — including the cases where one of the others is clearly a
better fit than Medea.

---

## Architecture & Philosophy Matrix

| | **Medea** | **Jellyfin** | **Emby** | **Kodi** |
| --- | --- | --- | --- | --- |
| **Model** | Hybrid: serverless (Local / Raw S3) **or** optional tiny Go control plane | Server–client (dedicated media server) | Server–client (dedicated media server) | Standalone player (optionally networked) |
| **License / pricing** | Open source, **AGPL-3.0**; **no paywall tiers** | **GPL-2.0**, 100% free, no premium tier | **Closed-source core**; free to use, **Emby Premiere** for many features | **GPL-2.0**, 100% free |
| **Idle RAM / CPU** | **~20 MB** for the optional server; client is a thin native player; fits a **1 GB** free-tier VM | Heavy .NET server; **2–4 GB RAM** recommended for comfortable scanning/transcoding | Heavy server, similar to Jellyfin, plus premium services | Runs locally; footprint depends on host (Raspberry Pi–class OK) |
| **Storage model** | **Plain folders** + **multi-cloud** (S3-compatible **and** Azure Blob) **presigned** offload; local disk driver with Range streaming | Local/network-mounted libraries; no native multi-cloud presigned offload | Local/network libraries; no native multi-cloud presigned offload | Local/network files; library is a local DB pointing at files |
| **Playback** | **Direct-play** via **`libmpv`** — no server-side transcoding, client decodes | Server **transcoding** (hardware/software) **and** direct-play | Server **transcoding** and direct-play | Local playback; broad codec support via its own player |
| **Transcoding** | **None** by design — relies on client decode + bandwidth | **Yes**, incl. free hardware transcoding | **Yes**; hardware transcoding gated behind Premiere | **Not a server** — decodes locally or allows passthrough |
| **Remote access** | Point the client at a hub URL, raw S3, or Tailscale/Cloudflare; one URL across clouds | Reverse proxy / VPN / Jellyfin Connect-style networking | Reverse proxy / Emby Connect | Not remote-server oriented; needs Jellyfin/Emby/VPN for that |
| **Multi-user sync** | Hub accounts, roles, per-user **storage scoping**; cross-device progress sync | Rich multi-user accounts, per-library permissions, watch state | Rich multi-user accounts and watch state (some gated) | Minimal; user profiles on one install, not cross-device servers |
| **Platform coverage** | **Android + Linux** (client); server on any Linux | Very broad: web, Android, iOS, TV, Roku, consoles, etc. | Very broad, incl. official TV & console apps | Very broad, incl. Raspberry Pi, TV boxes, many add-ons |

---

## Medea

A thin, stateless Flutter client (`libmpv`) that streams straight from where your
media lives — a local folder, a raw S3-compatible bucket, or an optional Go hub
that mints short-lived presigned URLs.

### Pros

- **Tiny footprint.** The optional hub runs in **~20 MB of RAM**, so it fits a
  **1 GB free-tier VM** (e.g. Oracle Cloud `E2.1.Micro`) that would choke on a
  full media server.
- **Serverless *or* multi-cloud.** Works completely offline against local folders
  or raw S3 with **no server at all**, or fronts many storage backends —
  S3-compatible **and** Azure Blob — behind **one URL**.
- **Zero paywalls.** No premium tier, no feature keys; everything ships under
  AGPL-3.0.
- **Direct-play `libmpv`.** Plays `.mkv`, styled `.ass` typesetting, multiple
  audio tracks and high-bitrate files on the client — plus **cross-storage**
  subtitle/audio handling and whole-item transfers between any two endpoints.
- **Built-in release schedule.** A **±7-day** airing calendar from AniList/TMDB,
  alongside the catalog.

### Cons

- **No server-side transcoding.** Playback relies on the **client's** decode
  ability and **bandwidth**; a weak device on a constrained link will struggle
  where a transcoding server would adapt the stream.
- **No Live TV / DVR.** Medea is a library streamer, not a tuner/DVR front-end.
- **Linux & Android focus.** No official Smart TV or console store apps yet; the
  server targets Linux.
- **Young ecosystem.** Smaller community, fewer plugins and third-party clients
  than the established projects.

---

## Jellyfin

The leading fully-free, community-driven media server; a GPL-2.0 fork lineage
that keeps **all** features free, including hardware transcoding and DVR.

### Pros

- **100% free & GPL-2.0.** No paywall: hardware transcoding, DVR, and the mobile
  apps are all included.
- **Large plugin & third-party client ecosystem**, with an active community and
  many community-maintained clients.
- **Zero telemetry** and fully self-hosted by default.
- **Rich multi-user** management, per-library permissions and watch state.

### Cons

- **Heavier .NET server footprint.** **2–4 GB RAM** is commonly recommended for
  comfortable library scanning and transcoding — a poor fit for the smallest
  free-tier VMs.
- **Requires a dedicated server** process running for any playback.
- **No native multi-cloud S3/Azure presigned offload.** Storage is typically
  local or network-mounted; cloud object storage isn't a first-class presigned
  backend the way it is in Medea.

---

## Emby

A long-standing commercial-friendly media server with polished first-party apps
and a premium subscription for advanced features.

### Pros

- **Polished first-party apps**, including official **Samsung/LG TV** and
  **PlayStation** store apps.
- **Strong Live TV / DVR** and **scheduled format conversion** (transcode to a
  target format/profile ahead of time).
- Broad platform reach and a mature feature set.

### Cons

- **Closed-source core.**
- **Emby Premiere** subscription or lifetime key is required for hardware
  transcoding, DVR, offline downloads, and full mobile playback.
- **Heavier server footprint**, comparable to Jellyfin's demands.

---

## Kodi

A standalone, 10-foot media-center application with unmatched skinning and
add-on flexibility; it plays files locally rather than serving them to many
devices.

### Pros

- **Unmatched UI skinning & add-on ecosystem.**
- **GPL open source.**
- **Runs locally on low-power hardware** like a Raspberry Pi.
- **Broad format support** and deep customization.

### Cons

- **Standalone player, not a remote multi-user server.** Remote streaming and
  **cross-device watch sync** need pairing with Jellyfin/Emby (via add-ons) or a
  complex shared-database (MySQL) setup.
- **UI built for 10-foot TVs**, which is awkward on mobile and desktop.
- Each device needs its own library/sync plumbing for a multi-room experience.

---

## When to Choose Which

| If you… | Choose |
| --- | --- |
| Have a **1 GB free-tier VM**, a large cloud bucket, and want **no transcoding** | **Medea** |
| Want to stream **directly from S3/Azure/local folders** with **no server required** | **Medea** |
| Care about **multi-cloud** (S3 **and** Azure Blob) behind **one URL** with per-user scoping | **Medea** |
| Want a **tiny Android + Linux client** that direct-plays everything `mpv` handles | **Medea** |
| Need **server-side/hardware transcoding**, Live TV/DVR, and a huge client ecosystem — **for free** | **Jellyfin** |
| Want **official TV/console apps** and **Premiere** convenience features and are fine paying | **Emby** |
| Want the **best 10-foot HTPC UI** and add-ons on a Raspberry Pi, primarily **local** playback | **Kodi** |
| Need **cross-device sync and remote streaming** *and* a rich UI on many platforms | **Jellyfin** (or **Emby** if you want its apps) |
| Run a **low-RAM VPS** and mainly watch on a phone/laptop you already own | **Medea** |

**Rule of thumb:** pick **Medea** when the constraint is *RAM, bandwidth, and
where the bytes already live*; pick **Jellyfin/Emby** when you need server-side
transcoding, DVR and a broad client matrix; pick **Kodi** when you want a
single-box 10-foot experience on low-power hardware.

---

See also: [`SERVER_SETUP.md`](SERVER_SETUP.md) for standing up the optional Medea
hub, and [`ARCHITECTURE.md`](ARCHITECTURE.md) for how the multi-source model and
per-item folder layout work.
