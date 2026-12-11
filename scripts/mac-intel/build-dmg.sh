#!/usr/bin/env bash
# Build OpenDub for Intel Macs running macOS 11 (Big Sur) or newer and wrap it in a DMG.
#
# Runs on a macOS Intel host (GitHub Actions: macos-15-intel). Everything native is compiled
# with -mmacosx-version-min=11.0 and CPU-only (AVX2) code so it starts on Big Sur:
#   * OpenDub itself      .NET 7 self-contained (osx-x64)   - the newest .NET whose runtime runs on macOS 10.15-11
#   * audio.cpp 0.9.0     built from the pinned commit      - Qwen3-ASR, diarization, IndexTTS2.5, BS-RoFormer
#   * llama.cpp b11429    built from the pinned commit      - Qwen3 4B translation
#   * FFmpeg / FFprobe    pinned static x86_64 builds       - checked: minimum macOS 10.13 / 11.0
#   * VLC 3.0.x          official intel64 build, bundled    - video / audio playback
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_CANDIDATE="$(cd "$SCRIPT_DIR/../.." && pwd)"

# Resolve the actual repository/project root. Some GitHub uploads preserve the
# enclosing OpenDub-Intel directory, placing src/ one level below the checkout.
if [[ -f "$ROOT_CANDIDATE/src/Dubbing.App/Dubbing.App.csproj" ]]; then
  ROOT="$ROOT_CANDIDATE"
elif [[ -f "$ROOT_CANDIDATE/OpenDub-Intel/src/Dubbing.App/Dubbing.App.csproj" ]]; then
  ROOT="$ROOT_CANDIDATE/OpenDub-Intel"
else
  PROJECT_FILE="$(find "$ROOT_CANDIDATE" -maxdepth 4 -type f -path '*/src/Dubbing.App/Dubbing.App.csproj' -print -quit 2>/dev/null || true)"
  if [[ -n "$PROJECT_FILE" ]]; then
    ROOT="$(cd "$(dirname "$PROJECT_FILE")/../.." && pwd)"
  else
    echo "ERROR: Could not locate src/Dubbing.App/Dubbing.App.csproj." >&2
    echo "Searched from: $ROOT_CANDIDATE" >&2
    echo "Expected: <project-root>/src/Dubbing.App/Dubbing.App.csproj" >&2
    exit 1
  fi
fi
SCRIPTS="$ROOT/scripts/mac-intel"
VERSION="0.1.0"
RID="osx-x64"
DEPLOY_TARGET="11.0"
MAX_MACOS_FOR_CHECK="11.7"

AUDIO_COMMIT="795c45fbde0a7d29c93b22199728ff5caaec02e5"   # audio.cpp v0.9.0
AUDIO_VERSION="0.9.0"
LLAMA_COMMIT="d81235049384534c167caea52b85a694f6103d14"   # llama.cpp b11429 (0.6.0)

FFMPEG_URL="https://github.com/eugeneware/ffmpeg-static/releases/download/b6.1.1/ffmpeg-darwin-x64"
FFMPEG_SHA="ebdddc936f61e14049a2d4b549a412b8a40deeff6540e58a9f2a2da9e6b18894"
FFPROBE_URL="https://github.com/descriptinc/ffmpeg-ffprobe-static/releases/download/b6.1.2-rc.1/ffprobe-darwin-x64"
FFPROBE_SHA="ce5414269f0efa1e88b5e23b57f801d5b9a40be554716544936e0332b4601a62"
FFMPEG_LICENSE_URL="https://github.com/eugeneware/ffmpeg-static/releases/download/b6.1.1/darwin-x64.LICENSE"
FFMPEG_README_URL="https://github.com/eugeneware/ffmpeg-static/releases/download/b6.1.1/darwin-x64.README"

VLC_VERSIONS=("3.0.24" "3.0.21" "3.0.20")

OUT="$ROOT/artifacts/mac-intel"
NATIVE="$OUT/native"            # cacheable: compiled audio.cpp / llama.cpp / downloads
STAGE="$OUT/stage"
APP="$STAGE/OpenDub.app"
MACOS="$APP/Contents/MacOS"
RES="$APP/Contents/Resources"
RT="$MACOS/runtimes/$RID"
JOBS="$(sysctl -n hw.logicalcpu 2>/dev/null || echo 4)"
AVAILABILITY_FALLBACK="false"

log()  { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33mWARNING: %s\033[0m\n' "$*"; echo "::warning::$*" 2>/dev/null || true; }
die()  { printf '\033[1;31mERROR: %s\033[0m\n' "$*" >&2; echo "::error::$*" 2>/dev/null || true; exit 1; }

[[ "$(uname -s)" == "Darwin" ]] || die "Run this on macOS (it needs hdiutil, sips, iconutil)."
[[ "$(uname -m)" == "x86_64" ]] || die "Run this on an Intel (x86_64) Mac runner. Found $(uname -m)."
command -v cmake   >/dev/null || die "cmake is required (brew install cmake)."
command -v dotnet  >/dev/null || die "dotnet SDK is required (see global.json)."
command -v python3 >/dev/null || die "python3 is required."

mkdir -p "$NATIVE" "$OUT"
rm -rf "$STAGE"; mkdir -p "$MACOS" "$RES" "$RT"/{audio,llama,ffmpeg}

GENERATOR=()
if command -v ninja >/dev/null; then GENERATOR=(-G Ninja); fi

fetch_commit() { # url commit dir
  local url="$1" commit="$2" dir="$3"
  if [[ -d "$dir/.git" ]] && [[ "$(git -C "$dir" rev-parse HEAD 2>/dev/null || true)" == "$commit" ]]; then
    git -C "$dir" reset --hard -q "$commit"; git -C "$dir" clean -fdxq -e build; return
  fi
  rm -rf "$dir"; mkdir -p "$dir"
  git -C "$dir" init -q
  git -C "$dir" remote add origin "$url"
  git -C "$dir" fetch -q --depth 1 origin "$commit"
  git -C "$dir" checkout -q FETCH_HEAD
  [[ "$(git -C "$dir" rev-parse HEAD)" == "$commit" ]] || die "Wrong commit fetched from $url"
  if [[ -f "$dir/.gitmodules" ]]; then git -C "$dir" submodule update --init --recursive --depth 1 -q; fi
}

download_verified() { # url sha256 dest
  local url="$1" sha="$2" dest="$3"
  if [[ -f "$dest" ]] && [[ "$(shasum -a 256 "$dest" | cut -d' ' -f1)" == "$sha" ]]; then return; fi
  curl -fL --retry 4 --retry-delay 5 -o "$dest.partial" "$url"
  [[ "$(shasum -a 256 "$dest.partial" | cut -d' ' -f1)" == "$sha" ]] || die "Checksum mismatch for $url"
  mv "$dest.partial" "$dest"
}

# ---------------------------------------------------------------------------------------------
log "1/7  .NET publish (self-contained, $RID)"
# ---------------------------------------------------------------------------------------------
dotnet --info | head -n 12
PROJECT="$ROOT/src/Dubbing.App/Dubbing.App.csproj"
[[ -f "$PROJECT" ]] || die "Project file not found: $PROJECT (resolved root: $ROOT)"
dotnet publish "$PROJECT" -c Release -r "$RID" --self-contained true \
  -p:PublishSingleFile=false -p:PublishTrimmed=false -p:RestorePackagesWithLockFile=false \
  -p:TreatWarningsAsErrors=false -o "$MACOS"
[[ -x "$MACOS/OpenDub" ]] || die "dotnet publish did not produce the OpenDub executable."
rm -rf "$MACOS/libvlc"   # Windows-only VLC payload from NuGet; macOS bundles VLC.app instead.

# ---------------------------------------------------------------------------------------------
log "2/7  audio.cpp $AUDIO_VERSION (CPU, AVX2, macOS $DEPLOY_TARGET)"
# ---------------------------------------------------------------------------------------------
AUDIO_SRC="$NATIVE/audio.cpp"
AUDIO_BIN="$NATIVE/audio-bin"
if [[ -x "$AUDIO_BIN/audiocpp_server" && -x "$AUDIO_BIN/audiocpp_cli" && -f "$AUDIO_BIN/.built-for-$AUDIO_COMMIT-$DEPLOY_TARGET" ]]; then
  echo "Using cached audio.cpp build."
else
  fetch_commit "https://github.com/0xShug0/audio.cpp.git" "$AUDIO_COMMIT" "$AUDIO_SRC"
  # std::to_chars(double) is only available from macOS 13.3, which would not run on Big Sur.
  # It is used for a debug-trace helper that already has an ostringstream fallback, so force the fallback.
  TRACE="$AUDIO_SRC/src/framework/debug/trace.cpp"
  grep -q 'const auto result = std::to_chars(buffer, buffer + sizeof(buffer), value, std::chars_format::general);' "$TRACE" \
    || die "audio.cpp source changed: trace.cpp patch no longer applies."
  python3 - "$TRACE" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); s = p.read_text()
old = 'const auto result = std::to_chars(buffer, buffer + sizeof(buffer), value, std::chars_format::general);'
new = 'struct { std::errc ec; char * ptr; } result = { std::errc::value_too_large, buffer }; (void) value; /* macOS 11: no std::to_chars(double) */'
assert old in s
p.write_text(s.replace(old, new))
PY

  build_audio() { # extra C++ flags
    rm -rf "$AUDIO_SRC/build"
    cmake -S "$AUDIO_SRC" -B "$AUDIO_SRC/build" ${GENERATOR[@]+"${GENERATOR[@]}"} \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_OSX_DEPLOYMENT_TARGET="$DEPLOY_TARGET" -DCMAKE_OSX_ARCHITECTURES=x86_64 \
      -DCMAKE_CXX_FLAGS="$1" \
      -DAUDIOCPP_VERSION="$AUDIO_VERSION" -DAUDIOCPP_DEPLOYMENT_BUILD=ON \
      -DAUDIOCPP_BUILD_NATIVE_MODEL_MANAGER=OFF \
      -DENGINE_ENABLE_CUDA=OFF -DENGINE_ENABLE_VULKAN=OFF -DENGINE_ENABLE_METAL=OFF -DGGML_METAL=OFF \
      -DENGINE_ENABLE_OPENMP=OFF -DGGML_OPENMP=OFF \
      -DENGINE_ENABLE_LLAMAFILE=ON -DENGINE_ENABLE_CUDA_GRAPHS=OFF \
      -DENGINE_ENABLE_NATIVE_CPU=OFF -DGGML_NATIVE=OFF \
      -DGGML_BLAS=OFF -DGGML_ACCELERATE=OFF
    cmake --build "$AUDIO_SRC/build" --parallel "$JOBS" --target audiocpp_cli audiocpp_server audiocpp_gguf
  }

  if ! build_audio ""; then
    warn "audio.cpp failed with macOS $DEPLOY_TARGET availability checks. Retrying with _LIBCPP_DISABLE_AVAILABILITY."
    AVAILABILITY_FALLBACK="true"
    build_audio "-D_LIBCPP_DISABLE_AVAILABILITY"
  fi
  rm -rf "$AUDIO_BIN"; mkdir -p "$AUDIO_BIN"
  cp "$AUDIO_SRC"/build/bin/audiocpp_* "$AUDIO_BIN/"
  cp -R "$AUDIO_SRC/model_specs" "$AUDIO_BIN/model_specs" 2>/dev/null || true
  cp "$AUDIO_SRC/LICENSE" "$AUDIO_BIN/LICENSE" 2>/dev/null || true
  echo "$AVAILABILITY_FALLBACK" > "$AUDIO_BIN/.availability-fallback"
  touch "$AUDIO_BIN/.built-for-$AUDIO_COMMIT-$DEPLOY_TARGET"
fi
[[ -f "$AUDIO_BIN/.availability-fallback" ]] && AVAILABILITY_FALLBACK="$(cat "$AUDIO_BIN/.availability-fallback")"
cp -R "$AUDIO_BIN/." "$RT/audio/"
rm -f "$RT/audio"/.built-for-* "$RT/audio/.availability-fallback"
"$RT/audio/audiocpp_server" --version | tee "$OUT/audio-version.txt"
grep -q "audio.cpp $AUDIO_VERSION" "$OUT/audio-version.txt" || die "audio.cpp --version does not report $AUDIO_VERSION (OpenDub checks this)."

# ---------------------------------------------------------------------------------------------
log "3/7  llama.cpp b11429 (CPU, AVX2, macOS $DEPLOY_TARGET)"
# ---------------------------------------------------------------------------------------------
LLAMA_SRC="$NATIVE/llama.cpp"
LLAMA_BIN="$NATIVE/llama-bin"
if [[ -x "$LLAMA_BIN/llama-server" && -f "$LLAMA_BIN/.built-for-$LLAMA_COMMIT-$DEPLOY_TARGET" ]]; then
  echo "Using cached llama.cpp build."
else
  fetch_commit "https://github.com/ggml-org/llama.cpp.git" "$LLAMA_COMMIT" "$LLAMA_SRC"
  build_llama() {
    rm -rf "$LLAMA_SRC/build"
    cmake -S "$LLAMA_SRC" -B "$LLAMA_SRC/build" ${GENERATOR[@]+"${GENERATOR[@]}"} \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_OSX_DEPLOYMENT_TARGET="$DEPLOY_TARGET" -DCMAKE_OSX_ARCHITECTURES=x86_64 \
      -DCMAKE_CXX_FLAGS="$1" -DCMAKE_C_FLAGS="$1" \
      -DBUILD_SHARED_LIBS=OFF \
      -DGGML_METAL=OFF -DGGML_NATIVE=OFF -DGGML_OPENMP=OFF -DGGML_BLAS=OFF -DGGML_ACCELERATE=OFF \
      -DLLAMA_OPENSSL=OFF -DLLAMA_CURL=OFF -DLLAMA_USE_PREBUILT_UI=OFF -DLLAMA_BUILD_UI=OFF \
      -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF
    cmake --build "$LLAMA_SRC/build" --config Release --parallel "$JOBS" --target llama-server
  }
  if ! build_llama ""; then
    warn "llama.cpp failed with macOS $DEPLOY_TARGET availability checks. Retrying with _LIBCPP_DISABLE_AVAILABILITY."
    AVAILABILITY_FALLBACK="true"
    build_llama "-D_LIBCPP_DISABLE_AVAILABILITY"
  fi
  rm -rf "$LLAMA_BIN"; mkdir -p "$LLAMA_BIN"
  cp "$LLAMA_SRC/build/bin/llama-server" "$LLAMA_BIN/"
  find "$LLAMA_SRC/build/bin" -maxdepth 1 -name '*.dylib' -exec cp {} "$LLAMA_BIN/" \;
  cp "$LLAMA_SRC/LICENSE" "$LLAMA_BIN/LICENSE" 2>/dev/null || true
  touch "$LLAMA_BIN/.built-for-$LLAMA_COMMIT-$DEPLOY_TARGET"
fi
cp -R "$LLAMA_BIN/." "$RT/llama/"
rm -f "$RT/llama"/.built-for-*
"$RT/llama/llama-server" --version 2>&1 | tee "$OUT/llama-version.txt" || true
grep -q "d81235049" "$OUT/llama-version.txt" || die "llama-server --version does not contain d81235049 (OpenDub checks this)."

# ---------------------------------------------------------------------------------------------
log "4/7  FFmpeg + FFprobe (pinned, x86_64)"
# ---------------------------------------------------------------------------------------------
DL="$NATIVE/downloads"; mkdir -p "$DL"
download_verified "$FFMPEG_URL"  "$FFMPEG_SHA"  "$DL/ffmpeg-darwin-x64"
download_verified "$FFPROBE_URL" "$FFPROBE_SHA" "$DL/ffprobe-darwin-x64"
cp "$DL/ffmpeg-darwin-x64"  "$RT/ffmpeg/ffmpeg"
cp "$DL/ffprobe-darwin-x64" "$RT/ffmpeg/ffprobe"
curl -fsSL --retry 3 -o "$RT/ffmpeg/LICENSE.txt"       "$FFMPEG_LICENSE_URL" || warn "Could not download the FFmpeg license text."
curl -fsSL --retry 3 -o "$RT/ffmpeg/BUILD-SOURCES.txt" "$FFMPEG_README_URL"  || warn "Could not download the FFmpeg build notes."
chmod +x "$RT/ffmpeg/ffmpeg" "$RT/ffmpeg/ffprobe" "$RT/audio"/audiocpp_* "$RT/llama/llama-server" "$MACOS/OpenDub"
"$RT/ffmpeg/ffmpeg" -version | head -n 1

# ---------------------------------------------------------------------------------------------
log "5/7  VLC (intel64) -> OpenDub.app/Contents/Frameworks/VLC.app"
# ---------------------------------------------------------------------------------------------
FRAMEWORKS="$APP/Contents/Frameworks"; mkdir -p "$FRAMEWORKS"
VLC_DMG=""
for v in "${VLC_VERSIONS[@]}"; do
  candidate="$DL/vlc-$v-intel64.dmg"
  if [[ -s "$candidate" ]] || curl -fL --retry 3 -o "$candidate.partial" "https://download.videolan.org/vlc/$v/macosx/vlc-$v-intel64.dmg"; then
    [[ -s "$candidate.partial" ]] && mv "$candidate.partial" "$candidate"
    VLC_DMG="$candidate"; VLC_VER="$v"; break
  fi
  rm -f "$candidate.partial"
done
[[ -n "$VLC_DMG" ]] || die "Could not download an intel64 VLC DMG from download.videolan.org."
echo "VLC $VLC_VER sha256: $(shasum -a 256 "$VLC_DMG" | cut -d' ' -f1)"
MOUNT="$(mktemp -d "$NATIVE/vlc-mount.XXXXXX")"
hdiutil attach "$VLC_DMG" -readonly -nobrowse -noverify -mountpoint "$MOUNT" >/dev/null
ditto "$MOUNT/VLC.app" "$FRAMEWORKS/VLC.app"
for attempt in 1 2 3 4 5; do hdiutil detach "$MOUNT" -quiet && break; sleep 3; hdiutil detach "$MOUNT" -force -quiet && break; done || true
[[ -f "$FRAMEWORKS/VLC.app/Contents/MacOS/lib/libvlc.dylib" ]] || die "libvlc.dylib not found inside the bundled VLC.app."

# ---------------------------------------------------------------------------------------------
log "6/7  App bundle metadata, icon, notices"
# ---------------------------------------------------------------------------------------------
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>OpenDub</string>
  <key>CFBundleDisplayName</key><string>OpenDub</string>
  <key>CFBundleIdentifier</key><string>com.opendub.studio</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleExecutable</key><string>OpenDub</string>
  <key>CFBundleIconFile</key><string>OpenDub</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMinimumSystemVersion</key><string>$DEPLOY_TARGET</string>
  <key>LSArchitecturePriority</key><array><string>x86_64</string></array>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
</dict></plist>
PLIST

ICONSET="$OUT/OpenDub.iconset"; rm -rf "$ICONSET"; mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s "$SCRIPTS/OpenDub-1024.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s*2)); sips -z $d $d "$SCRIPTS/OpenDub-1024.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$RES/OpenDub.icns" || warn "iconutil failed; the app will use the default icon."

mkdir -p "$STAGE/_docs"
cp "$ROOT/LICENSE" "$ROOT/THIRD-PARTY-NOTICES.md" "$MACOS/" 2>/dev/null || true
cp -R "$ROOT/licenses" "$MACOS/licenses" 2>/dev/null || true
rm -rf "$STAGE/_docs"
cat > "$MACOS/build-info.json" <<JSON
{ "version": "$VERSION", "runtime": "$RID", "minimumMacOS": "$DEPLOY_TARGET", "dotnet": "net7.0",
  "audioCpp": "$AUDIO_VERSION ($AUDIO_COMMIT)", "llamaCpp": "b11429 ($LLAMA_COMMIT)", "vlc": "${VLC_VER}",
  "libcxxAvailabilityFallback": $AVAILABILITY_FALLBACK, "builtAtUtc": "$(date -u +%Y-%m-%dT%H:%M:%SZ)" }
JSON

# ---------------------------------------------------------------------------------------------
log "7/7  Checks and DMG"
# ---------------------------------------------------------------------------------------------
# Files we build ourselves must run on Big Sur. Third-party files (VLC, FFmpeg) only warn.
python3 -I "$SCRIPTS/check_minos.py" "$APP" --max "$MAX_MACOS_FOR_CHECK" \
  --strict "Contents/MacOS/runtimes/$RID/audio" "Contents/MacOS/runtimes/$RID/llama" \
           "Contents/MacOS/OpenDub" "Contents/MacOS/libcoreclr" "Contents/MacOS/libclrjit" \
           "Contents/MacOS/libhostfxr" "Contents/MacOS/libhostpolicy" "Contents/MacOS/libSystem.Native" \
  | tee "$OUT/minos-report.txt"

# Self-check (runs audio/llama/ffmpeg --version and starts libvlc). Informational on the build machine.
if "$MACOS/OpenDub" --self-check 2>&1 | tee "$OUT/self-check.txt"; then
  echo "Self-check passed."
else
  warn "OpenDub --self-check failed on the build machine. See self-check.txt. The DMG is still produced."
fi

DMG="$OUT/OpenDub-$VERSION-osx-x64-macOS11.dmg"
rm -f "$DMG"
ln -sfn /Applications "$STAGE/Applications"
cp "$ROOT/docs/mac-intel/README-AR.txt" "$STAGE/READ ME FIRST.txt" 2>/dev/null || true
for attempt in 1 2 3 4 5; do
  if hdiutil create -volname "OpenDub" -srcfolder "$STAGE" -ov -format UDZO "$DMG"; then break; fi
  warn "hdiutil create failed (attempt $attempt); retrying."
  hdiutil detach /Volumes/OpenDub -force -quiet 2>/dev/null || true
  sleep 5
done
[[ -s "$DMG" ]] || die "DMG creation failed."
( cd "$OUT" && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256" )
ls -lh "$DMG"
log "Done: $DMG"
