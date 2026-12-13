#!/usr/bin/env bash
#
# install.sh — interactive installer / uninstaller for the Medea hub server.
#
# Supported: Ubuntu 26.04 LTS, Debian, Arch Linux, Fedora (x86_64 / aarch64).
#
# Usage:
#   sudo bash install.sh [--binary /path/to/medea-server]
#
# The script prefers a whiptail TUI, falls back to dialog, and finally to plain
# ANSI/read prompts, so it works even on a minimal server with no TUI packages.
#
# It is intentionally dependency-light and POSIX/Bash friendly; only coreutils,
# systemd and (optionally) a TUI package are assumed.

set -Eeuo pipefail

# --- Configuration ----------------------------------------------------------

readonly SCRIPT_NAME="install.sh"
readonly SERVICE_NAME="medea-server"
readonly SERVICE_FILE="/etc/systemd/system/medea-server.service"
readonly BIN_PATH="/usr/local/bin/medea-server"
readonly CONFIG_DIR="/etc/medea"
readonly ENV_FILE="/etc/medea/medea.env"
readonly DEFAULT_ADDR="127.0.0.1:8080"
readonly DEFAULT_DATA_DIR="/var/lib/medea"
readonly GITHUB_REPO="${MEDEA_GITHUB_REPO:-Sandipan04/medea}"
readonly RELEASE_BASE="${MEDEA_RELEASE_BASE:-https://github.com/${GITHUB_REPO}/releases/latest/download}"
readonly APP_VERSION="${MEDEA_VERSION:-dev}"

# Filled in by detection / prompts.
UI_TOOL=""
DISTRO=""
ARCH=""
GOARCH=""
BINARY_SRC=""
LISTEN_ADDR=""
DATA_DIR=""
TMDB_TOKEN=""
OS_API_KEY=""
ADMIN_USER=""
ADMIN_PASS=""

# --- Error handling ---------------------------------------------------------

trap 'on_error $? $LINENO' ERR

on_error() {
    local status="$1" line="$2"
    printf '\n[!] %s failed at line %s (exit %s).\n' "$SCRIPT_NAME" "$line" "$status" >&2
    printf '    Re-run with: bash -x %s\n' "$SCRIPT_NAME" >&2
    exit "$status"
}

# --- Usage / argument parsing ----------------------------------------------

usage() {
    cat <<EOF
Usage: sudo bash ${SCRIPT_NAME} [options]

Options:
  --binary <path>   Install a prebuilt medea-server binary from <path>
                    (handy after: scp medea-server root@host:/root/).
  -h, --help        Show this help and exit.

Without --binary the installer builds from source when Go is available in the
repository, otherwise it downloads the matching release asset
(medea-server-linux-<arch>) from GitHub Releases.
EOF
}

parse_args() {
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --binary)
                if [ "$#" -lt 2 ] || [ -z "${2:-}" ]; then
                    printf 'Error: --binary requires a path argument.\n' >&2
                    exit 2
                fi
                BINARY_SRC="$2"
                shift 2
                ;;
            --binary=*)
                BINARY_SRC="${1#*=}"
                shift
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            *)
                printf 'Error: unknown argument: %s\n\n' "$1" >&2
                usage >&2
                exit 2
                ;;
        esac
    done
}

# --- Privilege / platform detection ----------------------------------------

require_root() {
    if [ "$(id -u)" -ne 0 ]; then
        cat >&2 <<EOF
Error: ${SCRIPT_NAME} must run as root (it writes to /etc, /usr/local/bin and
       manages systemd units).

Re-run it with sudo:
  sudo bash $(printf '%q' "$0")
EOF
        exit 1
    fi
}

detect_os() {
    local os_id="" os_like=""
    if [ -r /etc/os-release ]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        os_id="${ID:-}"
        os_like="${ID_LIKE:-}"
    fi

    case "$os_id" in
        ubuntu) DISTRO="ubuntu" ;;
        debian) DISTRO="debian" ;;
        arch|archarm|manjaro) DISTRO="arch" ;;
        fedora) DISTRO="fedora" ;;
        *)
            case " ${os_like} " in
                *" ubuntu "*) DISTRO="ubuntu" ;;
                *" debian "*) DISTRO="debian" ;;
                *" arch "*) DISTRO="arch" ;;
                *" fedora "*|*" rhel "*) DISTRO="fedora" ;;
                *) DISTRO="" ;;
            esac
            ;;
    esac

    if [ -z "$DISTRO" ]; then
        printf 'Error: unsupported distribution (ID=%s, ID_LIKE=%s).\n' \
            "${os_id:-unknown}" "${os_like:-unknown}" >&2
        printf 'Supported: Ubuntu 26.04 LTS, Debian, Arch Linux, Fedora.\n' >&2
        exit 1
    fi
}

detect_arch() {
    local machine
    machine="$(uname -m)"
    case "$machine" in
        x86_64|amd64)
            ARCH="amd64"
            GOARCH="amd64"
            ;;
        aarch64|arm64)
            ARCH="arm64"
            GOARCH="arm64"
            ;;
        *)
            printf 'Error: unsupported architecture: %s (need x86_64 or aarch64).\n' "$machine" >&2
            exit 1
            ;;
    esac
}

detect_ui() {
    UI_TOOL=""
    if command -v whiptail >/dev/null 2>&1; then
        UI_TOOL="whiptail"
    elif command -v dialog >/dev/null 2>&1; then
        UI_TOOL="dialog"
    fi

    # A full-screen TUI needs a real terminal; otherwise use read prompts.
    if [ -n "$UI_TOOL" ] && { [ ! -t 0 ] || [ ! -t 1 ]; }; then
        UI_TOOL=""
    fi
}

interactive_ui() {
    [ -n "$UI_TOOL" ] && [ -t 0 ] && [ -t 1 ]
}

# --- TUI abstraction --------------------------------------------------------

tui_menu() {
    # Args: title, text, then tag/description pairs. Prints the chosen tag.
    local title="$1" text="$2"
    shift 2
    local -a items=("$@")

    if interactive_ui; then
        "$UI_TOOL" --title "$title" --default-item "${items[0]:-}" \
            --menu "$text" 18 78 10 "${items[@]}" 3>&1 1>&2 2>&3
        return
    fi

    printf '\n== %s ==\n%s\n' "$title" "$text" >&2
    local -a tags=()
    local i=1 tag desc
    while [ "$#" -ge 2 ]; do
        tag="$1"; desc="$2"
        printf '  %d) %s — %s\n' "$i" "$tag" "$desc" >&2
        tags+=("$tag")
        shift 2
        i=$((i + 1))
    done

    local choice
    while :; do
        printf 'Select [1-%d]: ' "${#tags[@]}" >&2
        if ! read -r choice; then
            return 1
        fi
        case "$choice" in
            ''|*[!0-9]*) printf 'Please enter a number.\n' >&2; continue ;;
        esac
        if [ "$choice" -ge 1 ] && [ "$choice" -le "${#tags[@]}" ]; then
            printf '%s\n' "${tags[$((choice - 1))]}"
            return 0
        fi
        printf 'Out of range.\n' >&2
    done
}

tui_input() {
    # Args: title, prompt, default. Prints the entered value.
    local title="$1" prompt="$2" default="${3:-}"

    if interactive_ui; then
        "$UI_TOOL" --title "$title" --inputbox "$prompt" 10 70 "$default" 3>&1 1>&2 2>&3
        return
    fi

    local value
    printf '\n== %s ==\n%s' "$title" "$prompt" >&2
    if [ -n "$default" ]; then
        printf ' [%s]' "$default" >&2
    fi
    printf ': ' >&2
    if ! read -r value; then
        return 1
    fi
    if [ -z "$value" ]; then
        value="$default"
    fi
    printf '%s\n' "$value"
}

tui_password() {
    # Args: title, prompt. Prints the entered (hidden) value.
    local title="$1" prompt="$2"

    if interactive_ui; then
        "$UI_TOOL" --title "$title" --passwordbox "$prompt" 10 70 3>&1 1>&2 2>&3
        return
    fi

    local value
    printf '\n== %s ==\n%s: ' "$title" "$prompt" >&2
    if ! read -rs value; then
        return 1
    fi
    printf '\n' >&2
    printf '%s\n' "$value"
}

tui_yesno() {
    # Args: title, prompt. Returns 0 for yes, 1 for no.
    local title="$1" prompt="$2"

    if interactive_ui; then
        "$UI_TOOL" --title "$title" --yesno "$prompt" 12 70 3>&1 1>&2 2>&3
        return
    fi

    local answer
    printf '\n== %s ==\n%s [y/N]: ' "$title" "$prompt" >&2
    if ! read -r answer; then
        return 1
    fi
    case "$answer" in
        y|Y|yes|YES) return 0 ;;
        *) return 1 ;;
    esac
}

tui_msgbox() {
    # Args: title, text. Best-effort acknowledgement dialog.
    local title="$1" text="$2"

    if interactive_ui; then
        "$UI_TOOL" --title "$title" --msgbox "$text" 15 78 3>&1 1>&2 2>&3 || true
        return
    fi

    printf '\n== %s ==\n%s\n' "$title" "$text" >&2
}

# --- Helpers ----------------------------------------------------------------

http_get() {
    local url="$1"
    if command -v curl >/dev/null 2>&1; then
        curl -fsS --max-time 10 "$url"
    elif command -v wget >/dev/null 2>&1; then
        wget -qO- --timeout=10 "$url"
    else
        return 1
    fi
}

nologin_path() {
    local path
    path="$(command -v nologin 2>/dev/null || true)"
    if [ -z "$path" ]; then
        for candidate in /usr/sbin/nologin /usr/bin/nologin /sbin/nologin; do
            if [ -x "$candidate" ]; then
                path="$candidate"
                break
            fi
        done
    fi
    printf '%s\n' "${path:-/usr/sbin/nologin}"
}

# --- Settings gathering -----------------------------------------------------

gather_settings() {
    local value

    value="$(tui_input "Listen address" \
        "Address the hub should bind to (use 127.0.0.1:8080 behind Caddy):" \
        "$DEFAULT_ADDR")" || { echo "Cancelled." >&2; exit 1; }
    LISTEN_ADDR="${value:-$DEFAULT_ADDR}"

    value="$(tui_input "Data directory" \
        "Directory for medea.db, WAL and secrets:" \
        "$DEFAULT_DATA_DIR")" || { echo "Cancelled." >&2; exit 1; }
    DATA_DIR="${value:-$DEFAULT_DATA_DIR}"

    value="$(tui_input "TMDB (optional)" \
        "TMDB Read Access Token (leave blank to skip):" "")" || true
    TMDB_TOKEN="$value"

    value="$(tui_input "OpenSubtitles (optional)" \
        "OpenSubtitles API key (leave blank to skip):" "")" || true
    OS_API_KEY="$value"

    value="$(tui_input "Admin account" "Admin username:" "admin")" \
        || { echo "Cancelled." >&2; exit 1; }
    ADMIN_USER="${value:-admin}"

    local first second
    while :; do
        first="$(tui_password "Admin password" "Password (minimum 6 characters):")" \
            || { echo "Cancelled." >&2; exit 1; }
        second="$(tui_password "Admin password" "Confirm password:")" \
            || { echo "Cancelled." >&2; exit 1; }

        if [ "$first" != "$second" ]; then
            tui_msgbox "Password mismatch" "The passwords do not match. Please try again."
            continue
        fi
        if [ "${#first}" -lt 6 ]; then
            tui_msgbox "Password too short" "The password must be at least 6 characters."
            continue
        fi
        ADMIN_PASS="$first"
        break
    done
}

# --- Binary acquisition -----------------------------------------------------

detect_module_dir() {
    local script_dir
    script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"

    for candidate in "$script_dir" "$script_dir/server" "$PWD" "$PWD/server"; do
        if [ -f "$candidate/go.mod" ] && [ -d "$candidate/cmd/medea-server" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

acquire_binary() {
    if [ -n "$BINARY_SRC" ]; then
        if [ ! -f "$BINARY_SRC" ]; then
            printf 'Error: --binary path does not exist: %s\n' "$BINARY_SRC" >&2
            exit 1
        fi
        tui_msgbox "Installing binary" "Installing ${BINARY_SRC} -> ${BIN_PATH}"
        install -m 0755 "$BINARY_SRC" "$BIN_PATH"
        return 0
    fi

    local module_dir
    if module_dir="$(detect_module_dir)" && command -v go >/dev/null 2>&1; then
        build_from_source "$module_dir"
        return 0
    fi

    download_release
}

build_from_source() {
    local module_dir="$1" tmp
    tmp="$(mktemp -d)"
    tui_msgbox "Building from source" \
        "Go detected. Building medea-server for linux/${GOARCH}..."

    if ! ( cd "$module_dir" && CGO_ENABLED=0 GOOS=linux GOARCH="$GOARCH" \
            go build -trimpath -ldflags "-s -w -X main.version=${APP_VERSION}" \
            -o "$tmp/medea-server" ./cmd/medea-server ); then
        rm -rf "$tmp"
        printf 'Error: go build failed in %s\n' "$module_dir" >&2
        exit 1
    fi

    install -m 0755 "$tmp/medea-server" "$BIN_PATH"
    rm -rf "$tmp"
}

download_release() {
    local asset url tmp
    asset="medea-server-linux-${ARCH}"
    url="${RELEASE_BASE}/${asset}"
    tmp="$(mktemp -d)"

    tui_msgbox "Downloading release" "Fetching ${asset}..."

    if command -v curl >/dev/null 2>&1; then
        if ! curl -fL --retry 3 --connect-timeout 15 -o "$tmp/medea-server" "$url"; then
            rm -rf "$tmp"
            printf 'Error: download failed: %s\n' "$url" >&2
            printf 'Tip: prebuilt binary missing? Download it manually (or scp it up)\n' >&2
            printf '     and re-run:  sudo bash %s --binary /path/to/medea-server-%s\n' "$SCRIPT_NAME" "$ARCH" >&2
            exit 1
        fi
    elif command -v wget >/dev/null 2>&1; then
        if ! wget -O "$tmp/medea-server" "$url"; then
            rm -rf "$tmp"
            printf 'Error: download failed: %s\n' "$url" >&2
            printf 'Tip: download the binary manually and re-run with --binary.\n' >&2
            exit 1
        fi
    else
        rm -rf "$tmp"
        printf 'Error: neither curl nor wget is available to download the release.\n' >&2
        exit 1
    fi

    chmod 0755 "$tmp/medea-server"
    install -m 0755 "$tmp/medea-server" "$BIN_PATH"
    rm -rf "$tmp"
}

# --- Install steps ----------------------------------------------------------

create_service_user() {
    local nologin
    nologin="$(nologin_path)"

    if ! getent group medea >/dev/null 2>&1; then
        groupadd --system medea 2>/dev/null || true
    fi

    if ! id -u medea >/dev/null 2>&1; then
        if command -v useradd >/dev/null 2>&1; then
            useradd --system --gid medea --home-dir "$DATA_DIR" \
                --no-create-home --shell "$nologin" medea
        else
            adduser --system --group --home "$DATA_DIR" --shell "$nologin" medea
        fi
    fi
}

prepare_data_dir() {
    install -d -m 0750 -o medea -g medea "$DATA_DIR"
}

write_env_file() {
    install -d -m 0755 "$CONFIG_DIR"

    local old_umask
    old_umask="$(umask)"
    umask 077

    {
        printf 'MEDEA_ADDR=%s\n' "$LISTEN_ADDR"
        printf 'MEDEA_DATA_DIR=%s\n' "$DATA_DIR"
        if [ -n "$TMDB_TOKEN" ]; then
            printf 'TMDB_READ_TOKEN=%s\n' "$TMDB_TOKEN"
        fi
        if [ -n "$OS_API_KEY" ]; then
            printf 'OPENSUBTITLES_API_KEY=%s\n' "$OS_API_KEY"
        fi
    } > "$ENV_FILE"

    umask "$old_umask"
    chmod 0600 "$ENV_FILE"
}

bootstrap_admin() {
    tui_msgbox "Admin account" "Creating admin user '${ADMIN_USER}' (runs medea-server create-admin)..."

    if ! "$BIN_PATH" create-admin \
            --data-dir "$DATA_DIR" \
            --username "$ADMIN_USER" \
            --password "$ADMIN_PASS"; then
        printf 'Error: failed to create the admin account.\n' >&2
        exit 1
    fi

    # The command runs as root, so hand the freshly written database back to
    # the service account.
    chown -R medea:medea "$DATA_DIR"
}

install_systemd_unit() {
    cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=Medea Hub Server
Documentation=https://github.com/${GITHUB_REPO}
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=medea
Group=medea
ExecStart=${BIN_PATH}
EnvironmentFile=-${ENV_FILE}
Environment=MEDEA_ADDR=${LISTEN_ADDR}
Environment=MEDEA_DATA_DIR=${DATA_DIR}
Restart=always
RestartSec=5s

# --- Resource limits: keep the hub tiny next to Garage and Caddy ---
LimitNOFILE=65536
MemoryMax=256M
TasksMax=64

# --- Privilege / filesystem hardening ---
NoNewPrivileges=yes
PrivateTmp=yes
PrivateDevices=yes
ProtectSystem=strict
ProtectHome=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectKernelLogs=yes
ProtectControlGroups=yes
ProtectClock=yes
ProtectHostname=yes
ProtectProc=invisible
ProcSubset=pid
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
RestrictNamespaces=yes
RestrictRealtime=yes
RestrictSUIDSGID=yes
LockPersonality=yes
MemoryDenyWriteExecute=yes
SystemCallArchitectures=native
SystemCallFilter=@system-service
SystemCallErrorNumber=EPERM
CapabilityBoundingSet=
AmbientCapabilities=
UMask=0077

# Only the data directory (SQLite DB, WAL, jwt.secret) is writable.
ReadWritePaths=${DATA_DIR}
StateDirectory=medea
StateDirectoryMode=0700

[Install]
WantedBy=multi-user.target
EOF

    chmod 0644 "$SERVICE_FILE"
    systemctl daemon-reload
}

enable_and_start() {
    systemctl enable --now "$SERVICE_NAME" 2>/dev/null || true
    if ! systemctl restart "$SERVICE_NAME"; then
        tui_msgbox "Start failed" \
            "medea-server failed to start.\n\nInspect with:\n  journalctl -u medea-server -n 50 --no-pager"
        return 1
    fi
}

# --- Optional Caddy integration --------------------------------------------

configure_caddy() {
    local domain="$1"
    local caddyfile="/etc/caddy/Caddyfile"
    local proxy_target="$LISTEN_ADDR"
    local stamp backup tmp
    local -a args=()

    case "$proxy_target" in
        :*) proxy_target="127.0.0.1${proxy_target}" ;;
    esac

    stamp="$(date +%Y%m%d%H%M%S)"
    backup="${caddyfile}.bak.${stamp}"

    install -d -m 0755 /etc/caddy
    if [ -f "$caddyfile" ]; then
        cp -a "$caddyfile" "$backup"
    else
        : > "$caddyfile"
    fi

    # Strip a previously managed block so re-running stays idempotent.
    tmp="$(mktemp)"
    awk '
        /^# BEGIN MEDEA MANAGED BLOCK$/ { skip = 1; next }
        /^# END MEDEA MANAGED BLOCK$/   { skip = 0; next }
        !skip { print }
    ' "$caddyfile" > "$tmp"

    {
        cat "$tmp"
        printf '\n# BEGIN MEDEA MANAGED BLOCK\n'
        printf '%s {\n' "$domain"
        printf '\tencode zstd gzip\n'
        printf '\thandle /api/* {\n'
        printf '\t\treverse_proxy %s\n' "$proxy_target"
        printf '\t}\n'
        printf '\thandle {\n'
        printf '\t\trespond "Medea hub API" 404\n'
        printf '\t}\n'
        printf '\tlog {\n'
        printf '\t\toutput stderr\n'
        printf '\t\tlevel WARN\n'
        printf '\t}\n'
        printf '}\n'
        printf '# END MEDEA MANAGED BLOCK\n'
    } > "$caddyfile"
    rm -f "$tmp"

    if command -v caddy >/dev/null 2>&1; then
        args=(validate --config "$caddyfile" --adapter caddyfile)
        if ! caddy "${args[@]}" >/dev/null 2>&1; then
            if [ -f "$backup" ]; then
                cp -a "$backup" "$caddyfile"
            fi
            tui_msgbox "Caddy error" \
                "Caddyfile validation failed; previous config restored.\nBackup: ${backup}"
            return 1
        fi
    fi

    systemctl reload caddy 2>/dev/null || systemctl restart caddy 2>/dev/null || true

    tui_msgbox "Caddy configured" \
        "Reverse proxy configured for /api/* on ${domain} -> ${proxy_target}.\nBackup: ${backup}"
    return 0
}

maybe_configure_caddy() {
    if ! command -v caddy >/dev/null 2>&1; then
        return 0
    fi

    if ! tui_yesno "Caddy detected" \
        "Caddy is installed. Configure a /api/* reverse proxy for Medea?\n\nThe existing Caddyfile is backed up first."; then
        return 0
    fi

    local domain
    if ! domain="$(tui_input "Caddy domain" \
            "Public domain for the Medea API (e.g. medea.example.com):" "")"; then
        tui_msgbox "Caddy" "No domain provided; skipping Caddy configuration."
        return 0
    fi

    domain="$(printf '%s' "$domain" | tr -d '[:space:]')"
    if [ -z "$domain" ]; then
        tui_msgbox "Caddy" "No domain provided; skipping Caddy configuration."
        return 0
    fi

    configure_caddy "$domain" || true
}

# --- Health verification ----------------------------------------------------

health_check() {
    local port health_url attempt response
    port="${LISTEN_ADDR##*:}"
    health_url="http://127.0.0.1:${port}/api/health"

    printf 'Waiting for %s ...\n' "$health_url" >&2

    for attempt in 1 2 3 4 5 6 7 8 9 10; do
        if response="$(http_get "$health_url" 2>/dev/null)"; then
            if printf '%s' "$response" | grep -q '"status":"ok"' \
                && printf '%s' "$response" | grep -q '"needsSetup":false'; then
                tui_msgbox "Success" \
                    "Medea server is healthy at ${health_url}\n\nOpen the app and sign in as '${ADMIN_USER}'."
                return 0
            fi
        fi
        sleep 1
    done

    tui_msgbox "Health check failed" \
        "Could not confirm status=ok and needsSetup=false at:\n  ${health_url}\n\nInspect with:\n  journalctl -u medea-server -n 50 --no-pager"
    return 1
}

# --- Install / uninstall flows ---------------------------------------------

do_install() {
    gather_settings

    acquire_binary
    create_service_user
    prepare_data_dir
    write_env_file
    bootstrap_admin
    maybe_configure_caddy
    install_systemd_unit

    if ! enable_and_start; then
        exit 1
    fi

    health_check || exit 1
}

do_uninstall() {
    local data_dir="$DEFAULT_DATA_DIR" line

    if [ -f "$ENV_FILE" ]; then
        line="$(grep -E '^MEDEA_DATA_DIR=' "$ENV_FILE" 2>/dev/null | tail -n 1 || true)"
        if [ -n "$line" ]; then
            data_dir="${line#MEDEA_DATA_DIR=}"
        fi
    fi

    if ! tui_yesno "Uninstall Medea Server" \
        "Stop the service and remove the binary, systemd unit and configuration?\n\nUnit:   ${SERVICE_FILE}\nBinary: ${BIN_PATH}\nConfig: ${CONFIG_DIR}"; then
        echo "Uninstall cancelled." >&2
        exit 0
    fi

    systemctl stop "$SERVICE_NAME" 2>/dev/null || true
    systemctl disable "$SERVICE_NAME" 2>/dev/null || true
    rm -f "$SERVICE_FILE"
    systemctl daemon-reload 2>/dev/null || true
    rm -f "$BIN_PATH"
    rm -rf "$CONFIG_DIR"

    if tui_yesno "Remove data directory" \
            "Also permanently delete the data directory (database, WAL, secrets)?\n\n${data_dir}"; then
        if [ -n "$data_dir" ] && [ "$data_dir" != "/" ] && [ -d "$data_dir" ]; then
            rm -rf -- "$data_dir"
            tui_msgbox "Uninstalled" "Medea Server and its data at ${data_dir} were removed."
        else
            tui_msgbox "Uninstalled" "Medea Server removed. Data directory not found: ${data_dir}"
        fi
    else
        tui_msgbox "Uninstalled" "Medea Server removed. Data preserved at ${data_dir}."
    fi
}

# --- Entry point ------------------------------------------------------------

main() {
    # When the installer is piped (e.g. `curl -fsSL ... | sudo bash`) stdin is
    # not a terminal, so whiptail/dialog/read prompts would fail. Re-attach to
    # the controlling terminal when one is available so the documented one-line
    # remote install (curl -o, then sudo bash) stays fully interactive.
    if [ ! -t 0 ] && [ -r /dev/tty ]; then
        exec </dev/tty
    fi

    parse_args "$@"
    require_root
    detect_os
    detect_arch
    detect_ui

    printf 'Medea installer: distro=%s arch=%s ui=%s\n' \
        "$DISTRO" "$ARCH" "${UI_TOOL:-read}"

    local mode
    if ! mode="$(tui_menu "Medea Server" "Choose an action:" \
            install "Install or upgrade Medea Server" \
            uninstall "Uninstall Medea Server")"; then
        echo "Cancelled." >&2
        exit 1
    fi

    case "$mode" in
        install) do_install ;;
        uninstall) do_uninstall ;;
        *) echo "Cancelled." >&2; exit 1 ;;
    esac
}

main "$@"
