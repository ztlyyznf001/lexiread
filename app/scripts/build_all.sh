#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# LexiRead Unified Tri-Platform Release Packager (iOS + Android + HarmonyOS)
#
# Reads pinned SDK versions from `<repo>/tool/sdk_versions.env`, caches SDKs
# persistently under `~/.cache/lexiread/sdks/`, builds all three mobile
# platforms in a single command, and writes artifacts + SHA-256 checksums to
# `<repo>/dist/` without touching `~/.config/flutter` or signing certificates.
#
# Usage:
#   ./scripts/build_all.sh                              # Build android,ios,ohos (release)
#   ./scripts/build_all.sh --mode debug                 # Build debug artifacts
#   ./scripts/build_all.sh --platforms android,ohos     # Build selected subset
#   ./scripts/build_all.sh --signed                     # Use Xcode signed IPA on iOS
#   ./scripts/build_all.sh --check                      # Run format + analyze + tests first
#   ./scripts/build_all.sh --strict-sdk                 # Fail if standard Flutter != pinned version
# ==============================================================================

MODE="release"
PLATFORMS="android,ios,ohos"
SIGNED_IOS="false"
RUN_CHECKS="false"
STRICT_SDK="false"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode)
      MODE="${2:-release}"
      shift 2
      ;;
    --platforms)
      PLATFORMS="${2:-android,ios,ohos}"
      shift 2
      ;;
    --signed)
      SIGNED_IOS="true"
      shift
      ;;
    --check)
      RUN_CHECKS="true"
      shift
      ;;
    --strict-sdk)
      STRICT_SDK="true"
      shift
      ;;
    -h|--help)
      sed -n '4,20p' "$0"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

if [[ "$MODE" != "release" && "$MODE" != "debug" ]]; then
  echo "ERROR: --mode must be 'release' or 'debug' (got '$MODE')" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_DIR="$(cd "$APP_DIR/.." && pwd)"
DIST_DIR="${DIST_DIR:-$REPO_DIR/dist}"

# Load single-source-of-truth SDK version manifest
VERSIONS_FILE="$REPO_DIR/tool/sdk_versions.env"
if [[ -f "$VERSIONS_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$VERSIONS_FILE"
fi
FLUTTER_STD_VERSION="${FLUTTER_STD_VERSION:-3.44.4}"
DART_SDK_LINE="${DART_SDK_LINE:-3.12.2}"
FLUTTER_OHOS_REPO="${FLUTTER_OHOS_REPO:-https://gitcode.com/openharmony-tpc/flutter_flutter.git}"
FLUTTER_OHOS_TAG="${FLUTTER_OHOS_TAG:-3.44.9+ohos-1.0.0}"

# Persistent SDK cache (outside ~/Documents iCloud sync & survives reboots)
SDK_CACHE_ROOT="${LEXIREAD_SDK_CACHE:-$HOME/.cache/lexiread/sdks}"
mkdir -p "$SDK_CACHE_ROOT"

# Read semver from pubspec.yaml (e.g., 1.0.0+1 -> 1.0.0)
APP_VERSION="$(awk '/^version:/{print $2}' "$APP_DIR/pubspec.yaml" | cut -d'+' -f1)"
APP_VERSION="${APP_VERSION:-1.0.0}"

# Resolve standard Flutter binary (priority: env -> persistent cache -> FVM -> workspace -> PATH)
if [[ -n "${FLUTTER_BIN:-}" && -x "$FLUTTER_BIN" ]]; then
  STD_FLUTTER="$FLUTTER_BIN"
elif [[ -x "$SDK_CACHE_ROOT/flutter-$FLUTTER_STD_VERSION/bin/flutter" ]]; then
  STD_FLUTTER="$SDK_CACHE_ROOT/flutter-$FLUTTER_STD_VERSION/bin/flutter"
elif [[ -x "$APP_DIR/.fvm/flutter_sdk/bin/flutter" ]]; then
  STD_FLUTTER="$APP_DIR/.fvm/flutter_sdk/bin/flutter"
elif [[ -x "/Users/zhaotianli/Documents/work/flutter/bin/flutter" ]]; then
  STD_FLUTTER="/Users/zhaotianli/Documents/work/flutter/bin/flutter"
elif command -v flutter >/dev/null 2>&1; then
  STD_FLUTTER="$(command -v flutter)"
else
  echo "ERROR: Standard Flutter SDK ($FLUTTER_STD_VERSION) not found. Set FLUTTER_BIN or install via FVM." >&2
  exit 1
fi
STD_FLUTTER_BIN_DIR="$(dirname "$STD_FLUTTER")"
STD_FLUTTER_ROOT="$(cd "$STD_FLUTTER_BIN_DIR/.." && pwd)"

# Verify resolved standard Flutter version against tool/sdk_versions.env
DETECTED_STD_VER="unknown"
if [[ -f "$STD_FLUTTER_ROOT/bin/cache/flutter.version.json" ]]; then
  DETECTED_STD_VER="$(python3 -c "import json,sys; print(json.load(open(sys.argv[1])).get('flutterVersion','unknown'))" \
    "$STD_FLUTTER_ROOT/bin/cache/flutter.version.json" 2>/dev/null || echo unknown)"
elif git -C "$STD_FLUTTER_ROOT" describe --tags --exact-match >/dev/null 2>&1; then
  DETECTED_STD_VER="$(git -C "$STD_FLUTTER_ROOT" describe --tags --exact-match 2>/dev/null || echo unknown)"
fi

if [[ "$DETECTED_STD_VER" != "unknown" && "$DETECTED_STD_VER" != "$FLUTTER_STD_VERSION" ]]; then
  echo "WARNING: Standard Flutter is $DETECTED_STD_VER, pinned manifest expects $FLUTTER_STD_VERSION (Dart $DART_SDK_LINE)." >&2
  if [[ "$STRICT_SDK" == "true" ]]; then
    echo "ERROR: Aborting because --strict-sdk was set." >&2
    exit 1
  fi
fi

# Isolated Flutter XDG config (CocoaPods mode, avoids touching user's ~/.config/flutter)
STD_XDG_CFG="$SDK_CACHE_ROOT/xdg-std"
mkdir -p "$STD_XDG_CFG"
if [[ ! -f "$STD_XDG_CFG/settings" ]]; then
  printf '{\n  "enable-swift-package-manager": false\n}\n' > "$STD_XDG_CFG/settings"
fi

# Temporary out-of-tree build dir prevents macOS iCloud FileProvider xattr detritus
# from breaking Xcode codesign inside ~/Documents.
TMP_BUILD_DIR="/tmp/lexiread_tri_build"
mkdir -p "$TMP_BUILD_DIR" "$DIST_DIR"

HAD_OHOS_OVERRIDES="false"
LINKED_TMP_BUILD="false"

cleanup() {
  if [[ "$LINKED_TMP_BUILD" == "true" && -L "$APP_DIR/build" ]]; then
    rm -f "$APP_DIR/build"
  fi
  if [[ "$HAD_OHOS_OVERRIDES" == "true" ]]; then
    rm -f "$APP_DIR/pubspec_overrides.yaml"
    (
      cd "$APP_DIR"
      XDG_CONFIG_HOME="$STD_XDG_CFG" "$STD_FLUTTER" pub get >/dev/null 2>&1 || true
    )
  fi
}
trap cleanup EXIT

attach_tmp_build_dir() {
  if [[ -L "$APP_DIR/build" ]]; then
    rm -f "$APP_DIR/build"
  elif [[ -d "$APP_DIR/build" ]]; then
    rm -rf "$APP_DIR/build"
  fi
  ln -s "$TMP_BUILD_DIR" "$APP_DIR/build"
  LINKED_TMP_BUILD="true"
}

has_platform() {
  [[ ",$PLATFORMS," == *",$1,"* ]]
}

# Ensure Homebrew tools (pod, etc.) + UTF-8 locale for CocoaPods on modern Ruby
export LANG="en_US.UTF-8"
export LC_ALL="en_US.UTF-8"
export PATH="/opt/homebrew/bin:$STD_FLUTTER_BIN_DIR:$PATH"

# Detect JDK for Android Gradle
if [[ -z "${ANDROID_JAVA_HOME:-}" ]]; then
  if [[ -d "/Applications/Android Studio.app/Contents/jbr/Contents/Home" ]]; then
    ANDROID_JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
  elif [[ -d "/Applications/DevEco-Studio.app/Contents/jbr/Contents/Home" ]]; then
    ANDROID_JAVA_HOME="/Applications/DevEco-Studio.app/Contents/jbr/Contents/Home"
  elif [[ -n "${JAVA_HOME:-}" ]]; then
    ANDROID_JAVA_HOME="$JAVA_HOME"
  fi
fi

# Auto-detect whether Google Maven is directly reachable; otherwise enable CN mirrors
if has_platform "android" && [[ -z "${LEXIREAD_CN_MIRROR:-}" ]]; then
  if curl -sfI --connect-timeout 3 --max-time 4 \
    https://dl.google.com/dl/android/maven2/master-index.xml >/dev/null 2>&1; then
    export LEXIREAD_CN_MIRROR=0
  else
    export LEXIREAD_CN_MIRROR=1
    export FLUTTER_STORAGE_BASE_URL="${FLUTTER_STORAGE_BASE_URL:-https://storage.flutter-io.cn}"
    echo ">>> Google Maven unreachable directly; enabled Aliyun + Flutter-CN mirrors (LEXIREAD_CN_MIRROR=1)"
  fi
fi

RESULTS=()
STARTED_ALL="$(date +%s)"

echo "=================================================================="
echo " LexiRead Tri-Platform Packager"
echo " Version:    v$APP_VERSION ($MODE)"
echo " Platforms:  $PLATFORMS"
echo " Std SDK:    $DETECTED_STD_VER (pinned: $FLUTTER_STD_VERSION / Dart $DART_SDK_LINE)"
echo " OHOS Tag:   $FLUTTER_OHOS_TAG (cache: $SDK_CACHE_ROOT)"
echo " Output:     $DIST_DIR"
echo "=================================================================="

cd "$APP_DIR"
rm -f "$APP_DIR/pubspec_overrides.yaml"

if [[ "$RUN_CHECKS" == "true" ]]; then
  echo ""
  echo ">>> [0/3] Running Dart format, flutter analyze & unit tests..."
  XDG_CONFIG_HOME="$STD_XDG_CFG" "$STD_FLUTTER" pub get
  XDG_CONFIG_HOME="$STD_XDG_CFG" "$STD_FLUTTER_BIN_DIR/dart" format --output=none --set-exit-if-changed lib test
  XDG_CONFIG_HOME="$STD_XDG_CFG" "$STD_FLUTTER" analyze --fatal-warnings --no-fatal-infos
  XDG_CONFIG_HOME="$STD_XDG_CFG" "$STD_FLUTTER" test
fi

# ------------------------------------------------------------------------------
# 1. Android (.apk)
# ------------------------------------------------------------------------------
if has_platform "android"; then
  echo ""
  echo ">>> [Android] Building $MODE APK..."
  T0="$(date +%s)"
  attach_tmp_build_dir
  XDG_CONFIG_HOME="$STD_XDG_CFG" "$STD_FLUTTER" pub get

  ANDROID_GRADLE_HOME="${GRADLE_USER_HOME:-$HOME/.gradle}"
  if [[ "${LEXIREAD_CN_MIRROR:-0}" == "1" ]]; then
    GRADLE_CN_HOME="$SDK_CACHE_ROOT/gradle-home-cn"
    mkdir -p "$GRADLE_CN_HOME/init.d" "$HOME/.gradle/caches" "$HOME/.gradle/wrapper"
    ln -sfn "$HOME/.gradle/caches" "$GRADLE_CN_HOME/caches"
    ln -sfn "$HOME/.gradle/wrapper" "$GRADLE_CN_HOME/wrapper"
    [[ -d "$HOME/.gradle/native" ]] && ln -sfn "$HOME/.gradle/native" "$GRADLE_CN_HOME/native"
    [[ -d "$HOME/.gradle/jdks" ]] && ln -sfn "$HOME/.gradle/jdks" "$GRADLE_CN_HOME/jdks"
    cat > "$GRADLE_CN_HOME/init.d/cn_mirror.gradle" <<'GRADLE_INIT'
def ALIYUN_GOOGLE = "https://maven.aliyun.com/repository/google"
def ALIYUN_PUBLIC = "https://maven.aliyun.com/repository/public"
def ALIYUN_PLUGIN = "https://maven.aliyun.com/repository/gradle-plugin"
def FLUTTER_CN_STORAGE = "https://storage.flutter-io.cn/download.flutter.io"

def rewriteRepos = { RepositoryHandler repos ->
    repos.all { ArtifactRepository repo ->
        if (repo instanceof MavenArtifactRepository) {
            def u = repo.url.toString()
            if (u.startsWith("https://dl.google.com/dl/android/maven2")) {
                repo.url = URI.create(ALIYUN_GOOGLE)
            } else if (u.startsWith("https://repo.maven.apache.org/maven2") || u.startsWith("https://repo1.maven.org/maven2")) {
                repo.url = URI.create(ALIYUN_PUBLIC)
            } else if (u.startsWith("https://plugins.gradle.org/m2")) {
                repo.url = URI.create(ALIYUN_PLUGIN)
            } else if (u.startsWith("https://storage.googleapis.com/download.flutter.io")) {
                repo.url = URI.create(FLUTTER_CN_STORAGE)
            }
        }
    }
}

beforeSettings { settings ->
    rewriteRepos(settings.pluginManagement.repositories)
    rewriteRepos(settings.dependencyResolutionManagement.repositories)
}

allprojects {
    buildscript {
        rewriteRepos(repositories)
    }
    rewriteRepos(repositories)
}
GRADLE_INIT
    ANDROID_GRADLE_HOME="$GRADLE_CN_HOME"
  fi

  if [[ -n "${ANDROID_JAVA_HOME:-}" ]]; then
    GRADLE_USER_HOME="$ANDROID_GRADLE_HOME" \
      JAVA_HOME="$ANDROID_JAVA_HOME" PATH="$ANDROID_JAVA_HOME/bin:$PATH" \
      XDG_CONFIG_HOME="$STD_XDG_CFG" "$STD_FLUTTER" build apk "--$MODE"
  else
    GRADLE_USER_HOME="$ANDROID_GRADLE_HOME" \
      XDG_CONFIG_HOME="$STD_XDG_CFG" "$STD_FLUTTER" build apk "--$MODE"
  fi

  APK_SRC="$TMP_BUILD_DIR/app/outputs/flutter-apk/app-$MODE.apk"
  APK_OUT="$DIST_DIR/LexiRead-$APP_VERSION-android-$MODE.apk"
  cp "$APK_SRC" "$APK_OUT"
  T1="$(date +%s)"
  RESULTS+=("Android|$APK_OUT|$((T1 - T0))s")
fi

# ------------------------------------------------------------------------------
# 2. iOS (.ipa)
# ------------------------------------------------------------------------------
if has_platform "ios"; then
  echo ""
  echo ">>> [iOS] Building $MODE IPA (signed=$SIGNED_IOS)..."
  T0="$(date +%s)"
  attach_tmp_build_dir
  XDG_CONFIG_HOME="$STD_XDG_CFG" "$STD_FLUTTER" pub get

  if [[ "$SIGNED_IOS" == "true" ]]; then
    XDG_CONFIG_HOME="$STD_XDG_CFG" "$STD_FLUTTER" build ipa "--$MODE"
    IPA_SRC="$(ls -t "$TMP_BUILD_DIR/ios/ipa/"*.ipa | head -n 1)"
    IPA_OUT="$DIST_DIR/LexiRead-$APP_VERSION-ios-$MODE-signed.ipa"
    cp "$IPA_SRC" "$IPA_OUT"
  else
    XDG_CONFIG_HOME="$STD_XDG_CFG" "$STD_FLUTTER" build ios "--$MODE" --no-codesign
    APP_BUNDLE="$TMP_BUILD_DIR/ios/iphoneos/Runner.app"
    if [[ ! -d "$APP_BUNDLE" ]]; then
      echo "ERROR: Expected iOS bundle not found at $APP_BUNDLE" >&2
      exit 1
    fi
    IPA_STAGE="/tmp/lexiread_ipa_stage"
    rm -rf "$IPA_STAGE"
    mkdir -p "$IPA_STAGE/Payload"
    cp -R "$APP_BUNDLE" "$IPA_STAGE/Payload/Runner.app"
    xattr -cr "$IPA_STAGE/Payload/Runner.app" 2>/dev/null || true
    IPA_OUT="$DIST_DIR/LexiRead-$APP_VERSION-ios-$MODE-unsigned.ipa"
    rm -f "$IPA_OUT"
    (cd "$IPA_STAGE" && zip -qry "$IPA_OUT" Payload)
    rm -rf "$IPA_STAGE"
  fi
  T1="$(date +%s)"
  RESULTS+=("iOS|$IPA_OUT|$((T1 - T0))s")
fi

# Unlink temporary Flutter build symlink before OHOS hvigor build
if [[ "$LINKED_TMP_BUILD" == "true" && -L "$APP_DIR/build" ]]; then
  rm -f "$APP_DIR/build"
  LINKED_TMP_BUILD="false"
fi

# ------------------------------------------------------------------------------
# 3. HarmonyOS / OpenHarmony (.hap)
# ------------------------------------------------------------------------------
if has_platform "ohos"; then
  echo ""
  echo ">>> [HarmonyOS] Building $MODE HAP..."
  T0="$(date +%s)"
  HAD_OHOS_OVERRIDES="true"
  LEXIREAD_SDK_CACHE="$SDK_CACHE_ROOT" "$SCRIPT_DIR/build_ohos_hap.sh" "$MODE"

  HAP_DIR="$APP_DIR/ohos/entry/build/default/outputs/default"
  if [[ -f "$HAP_DIR/entry-default-signed.hap" ]]; then
    HAP_SRC="$HAP_DIR/entry-default-signed.hap"
    HAP_OUT="$DIST_DIR/LexiRead-$APP_VERSION-ohos-arm64-$MODE-signed.hap"
  else
    HAP_SRC="$HAP_DIR/entry-default-unsigned.hap"
    HAP_OUT="$DIST_DIR/LexiRead-$APP_VERSION-ohos-arm64-$MODE-unsigned.hap"
  fi
  cp "$HAP_SRC" "$HAP_OUT"
  T1="$(date +%s)"
  RESULTS+=("HarmonyOS|$HAP_OUT|$((T1 - T0))s")
fi

# Generate SHA-256 manifest for all built artifacts
SUMS_FILE="$DIST_DIR/SHA256SUMS.txt"
: > "$SUMS_FILE"
echo ""
echo "=================================================================="
echo " Build Summary (total $(( $(date +%s) - STARTED_ALL ))s)"
echo "=================================================================="
for entry in "${RESULTS[@]}"; do
  IFS='|' read -r plat file dur <<< "$entry"
  size="$(ls -lh "$file" | awk '{print $5}')"
  hash="$(shasum -a 256 "$file" | awk '{print $1}')"
  printf "%s  %s\n" "$hash" "$(basename "$file")" >> "$SUMS_FILE"
  printf "  [✓] %-10s %-48s %6s  (%s)\n" "$plat" "$(basename "$file")" "$size" "$dur"
done
echo "  Checksums -> $SUMS_FILE"
echo "=================================================================="
