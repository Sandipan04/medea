#!/bin/sh
# Portable installer for the Medea Linux release tarball.
#
# Usage:
#   sudo ./install.sh
#
# Installs the application into /opt/medea and registers a launcher, a desktop
# entry and an icon. Use your distribution's package (pacman -U) when possible;
# this script exists for systems without a native package.
set -e

if [ "$(id -u)" -ne 0 ]; then
    echo "Please run as root (sudo ./install.sh)." >&2
    exit 1
fi

here=$(cd "$(dirname "$0")" && pwd)
prefix=/opt/medea

echo "Installing Medea to $prefix ..."
mkdir -p "$prefix"
cp -a "$here/medea" "$here/lib" "$here/data" "$prefix/"

install -Dm755 "$here/medea.sh" /usr/bin/medea
install -Dm644 "$here/medea.desktop" /usr/share/applications/medea.desktop
install -Dm644 "$here/medea.svg" /usr/share/icons/hicolor/scalable/apps/medea.svg

# Refresh desktop/icon caches when the helpers are available.
if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database -q /usr/share/applications || true
fi
if command -v gtk-update-icon-cache >/dev/null 2>&1; then
    gtk-update-icon-cache -f -t /usr/share/icons/hicolor >/dev/null 2>&1 || true
fi

echo "Done. Launch Medea from your app menu or run: medea"
