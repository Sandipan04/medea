# Building from Source

Medea is a standard Flutter application. Builds are supported on **Arch Linux**
for the Linux desktop target and Android APKs; the same steps work on any Linux
with the right SDKs.

---

## 1. Prerequisites (Arch Linux)

Install the native toolchain and libraries:

```fish
sudo pacman -S --needed base-devel clang cmake ninja pkgconf gtk3 mpv libsecret git go
```

Install the **Flutter SDK** (stable) and put it on your `PATH`. This repository
expects Flutter with Linux desktop support enabled:

```fish
git clone https://github.com/flutter/flutter.git -b stable ~/development/flutter
fish_add_path ~/development/flutter/bin
flutter --version
flutter config --enable-linux-desktop
```

> If you already keep the SDK in `~/My_Codes/medea/development/flutter`, the
> repo's `.gitignore` excludes it from version control — use whichever path you
> prefer.

Run the doctor:

```fish
flutter doctor -v
```

---

## 2. Fetch dependencies and verify

Always run Flutter commands from `app/`:

```fish
cd ~/My_Codes/medea/app
flutter pub get
flutter analyze
flutter test
```

`flutter analyze` must be clean and `flutter test` must pass before releasing.

---

## 3. Build the Linux desktop app

```fish
cd ~/My_Codes/medea/app
flutter build linux --release
```

The release bundle is written to:

```
app/build/linux/x64/release/bundle/
├── medea          # the executable
├── lib/           # bundled shared libraries
└── data/          # Flutter assets
```

Run it directly:

```fish
cd ~/My_Codes/medea/app/build/linux/x64/release/bundle
./medea
```

### Why a launcher wrapper exists

The Linux runner links `libgcc_s` early to avoid a crash between `libluajit`
(bundled by `media_kit`) and Flutter's engine unwinder
(`_Unwind_RaiseException` → SIGSEGV). The installed launcher (`/usr/bin/medea`)
additionally preloads it:

```sh
export LD_PRELOAD="/usr/lib/libgcc_s.so.1${LD_PRELOAD:+:$LD_PRELOAD}"
exec /opt/medea/medea "$@"
```

During development you can use the repo's helper, which does the same:

```fish
cd ~/My_Codes/medea
./run_linux.fish
```

---

## 4. Android SDK setup

Install the Android command-line tools (or Android Studio) and accept licenses:

```fish
sudo pacman -S --needed android-tools
```

Set `ANDROID_HOME` (via fish config, not a shell snippet in this repo):

```fish
set -Ux ANDROID_HOME ~/Android/Sdk
fish_add_path $ANDROID_HOME/cmdline-tools/latest/bin
fish_add_path $ANDROID_HOME/platform-tools
```

Install the required platforms/build-tools and accept licenses:

```fish
sdkmanager "platform-tools" "platforms;android-35" "build-tools;35.0.0"
flutter doctor --android-licenses
flutter doctor -v
```

Then build:

```fish
cd ~/My_Codes/medea/app
flutter build apk --release --split-per-abi   # per-ABI APKs
flutter build apk --release                    # universal APK
```

Outputs:

| File | Use |
| --- | --- |
| `build/app/outputs/flutter-apk/app-arm64-v8a-release.apk` | Most phones/tablets |
| `build/app/outputs/flutter-apk/app-release.apk` | Universal fallback |

`minSdk` is **24** (Android 7.0) and the application id is
`com.personal.medea`.

---

## 5. Release signing (optional, recommended)

Without signing configuration, release APKs are signed with the **debug** key so
fresh clones still build. For a real release, create your own keystore.

### Generate a keystore

```fish
mkdir -p ~/keys
keytool -genkey -v -keystore ~/keys/medea-release.jks -storetype PKCS12 -keyalg RSA -keysize 2048 -validity 10000 -alias medea
```

Keep this file **outside** the repository.

### Add `key.properties`

Create `app/android/key.properties` (this path is git-ignored):

```properties
storePassword=YOUR_STORE_PASSWORD
keyPassword=YOUR_KEY_PASSWORD
keyAlias=medea
storeFile=/home/YOU/keys/medea-release.jks
```

Use an **absolute** `storeFile` path. `app/android/app/build.gradle.kts` loads
this file when it exists; otherwise it falls back to debug signing:

- present → a `release` signingConfig is created and used for `buildTypes.release`;
- absent → `buildTypes.release` uses the debug config, so the build still works.

Never commit the keystore or `key.properties` — `.gitignore` excludes `*.jks`,
`*.keystore` and `key.properties`.

### Verify the signature

```fish
apksigner verify --print-certs app/build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
```

---

## 6. Packaging for Arch Linux

The local `PKGBUILD` packages the compiled Linux bundle (no downloads):

```fish
cd ~/My_Codes/medea/packaging/arch
makepkg -f
```

This produces `medea-2.0.0-1-x86_64.pkg.tar.zst`, installable with:

```fish
sudo pacman -U medea-2.0.0-1-x86_64.pkg.tar.zst
```

`PKGBUILD.aur-bin` is a ready-to-publish AUR template for `medea-bin`; it already
points at `Sandipan04/medea`, so replace the `SKIP` checksum with the SHA-256 of
the uploaded release tarball before publishing.

---

## 7. Building the Medea Hub Server

The optional hub server is a single static Go binary (no cgo):

```fish
cd ~/My_Codes/medea/server
set -x CGO_ENABLED 0
set -x GOOS linux
set -x GOARCH amd64   # or arm64
and go build -trimpath -ldflags "-s -w -X main.version=2.0.0" -o medea-server ./cmd/medea-server
```

Run it directly (`./medea-server`), create an admin with
`./medea-server create-admin --username admin --password …`, and point the app at
it as a **Medea Hub Server** source. Verify the server before shipping:

```fish
cd ~/My_Codes/medea/server; and go test ./...
```

For a one-line install on a remote VM, use `server/install.sh` (see
[docs/SERVER_SETUP.md](SERVER_SETUP.md)).

---

## 8. One-command release

Build everything — Linux tarball, Arch package, Android APKs, both static
`medea-server` binaries and `SHA256SUMS.txt` — with the release script:

```fish
cd ~/My_Codes/medea/packaging
./build_release.fish
```

Artifacts land in `dist/`:

```
dist/
├── medea-v2.0.0-linux-x86_64.tar.gz
├── medea-2.0.0-1-x86_64.pkg.tar.zst
├── medea-v2.0.0-android-arm64.apk
├── medea-v2.0.0-android-universal.apk
├── medea-server-linux-amd64
├── medea-server-linux-arm64
└── SHA256SUMS.txt
```

Upload these to the GitHub release tagged `v2.0.0`. The script reads `pkgver`
and `pkgrel` directly from `packaging/arch/PKGBUILD`, so bumping it there (and
in `app/pubspec.yaml`) is all that is required for the next release.

---

## 9. Repository hygiene

Before committing:

```fish
cd ~/My_Codes/medea
git --no-optional-locks status
```

Confirm that no SDK directories (`development/`, `Android/`), keystores, or
`key.properties` are staged. If `flutter analyze` reports anything, fix the
underlying issue rather than suppressing the lint.
