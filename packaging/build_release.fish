#!/usr/bin/env fish
# One-command release builder for Medea.
#
# Produces, under dist/:
#   medea-v<pkgver>-linux-x86_64.tar.gz          (portable bundle)
#   medea-<pkgver>-<pkgrel>-x86_64.pkg.tar.zst   (Arch package)
#   medea-v<pkgver>-android-arm64.apk            (arm64-v8a APK)
#   medea-v<pkgver>-android-universal.apk        (universal APK)
#   SHA256SUMS.txt                               (checksums for all of the above)
#
# The version is parsed from packaging/arch/PKGBUILD, so bumping pkgver there
# (and in app/pubspec.yaml) is all that is needed to cut a new release.
#
# Prerequisites:
#   * Flutter on PATH (development/flutter/bin).
#   * Android SDK configured for `flutter build apk`.
#   * makepkg from base-devel (Arch Linux).
#
# Run from anywhere:
#   ./packaging/build_release.fish

set -l arch x86_64

set -l script_dir (realpath (dirname (status --current-filename)))
set -l root (realpath $script_dir/..)
set -l app_dir $root/app
set -l dist $root/dist
set -l arch_dir $root/packaging/arch

# Single source of truth: parse the version from the Arch PKGBUILD.
set -l pkgbuild $arch_dir/PKGBUILD
if not test -f $pkgbuild
    echo "error: PKGBUILD not found: $pkgbuild" >&2
    exit 1
end
set -l pkgver (grep -E '^pkgver=' $pkgbuild | head -n1 | string replace 'pkgver=' '')
set -l pkgrel (grep -E '^pkgrel=' $pkgbuild | head -n1 | string replace 'pkgrel=' '')
if test -z "$pkgver"
    echo "error: could not parse pkgver from $pkgbuild" >&2
    exit 1
end
if test -z "$pkgrel"
    set pkgrel 1
end

echo "==> Medea release v$pkgver ($arch)"
echo "    repo: $root"

# --- Sanity checks ---------------------------------------------------------
for tool in flutter tar sha256sum realpath
    if not command -q $tool
        echo "error: '$tool' not found on PATH" >&2
        exit 1
    end
end

if not test -d $app_dir
    echo "error: app directory not found: $app_dir" >&2
    exit 1
end

mkdir -p $dist

# --- 1. Linux release build ------------------------------------------------
echo ""
echo "==> [1/6] Building Linux release ..."
pushd $app_dir
or exit 1
flutter build linux --release
or begin
    echo "error: flutter build linux --release failed" >&2
    popd
    exit 1
end
popd

# --- 2. Android release builds ---------------------------------------------
echo ""
echo "==> [2/6] Building Android APKs (split-per-abi + universal) ..."
pushd $app_dir
or exit 1
flutter build apk --release --split-per-abi
or begin
    echo "error: flutter build apk --release --split-per-abi failed" >&2
    popd
    exit 1
end
flutter build apk --release
or begin
    echo "error: flutter build apk --release failed" >&2
    popd
    exit 1
end
popd

# --- 3. Linux portable tarball ---------------------------------------------
echo ""
echo "==> [3/6] Packaging Linux tarball ..."
set -l bundle $app_dir/build/linux/x64/release/bundle
if not test -d $bundle
    echo "error: Linux bundle not found: $bundle" >&2
    exit 1
end

set -l tarname medea-v$pkgver-linux-$arch
set -l stage (mktemp -d)
set -l stage_pkg $stage/$tarname
mkdir -p $stage_pkg
cp -a $bundle/. $stage_pkg/
cp -a $arch_dir/medea.sh $arch_dir/medea.desktop $arch_dir/medea.svg $arch_dir/install.sh $stage_pkg/
tar -czf $dist/$tarname.tar.gz -C $stage $tarname
or begin
    echo "error: failed to create $tarname.tar.gz" >&2
    rm -rf $stage
    exit 1
end
rm -rf $stage
echo "    -> $dist/$tarname.tar.gz"

# --- 4. Arch package via makepkg -------------------------------------------
echo ""
echo "==> [4/6] Building Arch package (makepkg -f) ..."
if not command -q makepkg
    echo "error: makepkg not found (install the 'base-devel' group)" >&2
    exit 1
end
pushd $arch_dir
or exit 1
makepkg -f
set -l makepkg_status $status
popd
if test $makepkg_status -ne 0
    echo "error: makepkg failed" >&2
    exit 1
end
set -l built_pkg $arch_dir/medea-$pkgver-$pkgrel-$arch.pkg.tar.zst
if not test -f $built_pkg
    echo "error: expected package not found: $built_pkg" >&2
    exit 1
end
cp -f $built_pkg $dist/
echo "    -> $dist/medea-$pkgver-$pkgrel-$arch.pkg.tar.zst"

# --- 5. Collect APKs -------------------------------------------------------
echo ""
echo "==> [5/6] Collecting Android APKs ..."
set -l apk_dir $app_dir/build/app/outputs/flutter-apk
set -l arm64_apk $apk_dir/app-arm64-v8a-release.apk
set -l universal_apk $apk_dir/app-release.apk
for apk in $arm64_apk $universal_apk
    if not test -f $apk
        echo "error: APK not found: $apk" >&2
        exit 1
    end
end
cp -f $arm64_apk $dist/medea-v$pkgver-android-arm64.apk
cp -f $universal_apk $dist/medea-v$pkgver-android-universal.apk
echo "    -> $dist/medea-v$pkgver-android-arm64.apk"
echo "    -> $dist/medea-v$pkgver-android-universal.apk"

# --- 6. SHA256SUMS ---------------------------------------------------------
echo ""
echo "==> [6/6] Generating checksums ..."
pushd $dist
or exit 1
sha256sum \
    medea-v$pkgver-linux-$arch.tar.gz \
    medea-$pkgver-$pkgrel-$arch.pkg.tar.zst \
    medea-v$pkgver-android-arm64.apk \
    medea-v$pkgver-android-universal.apk \
    > SHA256SUMS.txt
set -l sums_status $status
popd
if test $sums_status -ne 0
    echo "error: failed to generate SHA256SUMS.txt" >&2
    exit 1
end

echo ""
echo "==> Release artifacts in $dist:"
ls -lh $dist
echo ""
echo "Done. Upload these files to the GitHub release v$pkgver."
