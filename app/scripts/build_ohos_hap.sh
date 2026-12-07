#!/usr/bin/env bash
set -euo pipefail

# Build a HarmonyOS (OpenHarmony) .hap package for LexiRead using the pinned
# OpenHarmony-SIG Flutter SDK from `tool/sdk_versions.env` and DevEco Studio.
#
# Usage:
#   ./scripts/build_ohos_hap.sh [release|debug]

MODE="${1:-release}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_DIR="$(cd "$APP_DIR/.." && pwd)"

# Load single-source-of-truth SDK version manifest
VERSIONS_FILE="$REPO_DIR/tool/sdk_versions.env"
if [[ -f "$VERSIONS_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$VERSIONS_FILE"
fi
FLUTTER_OHOS_REPO="${FLUTTER_OHOS_REPO:-https://gitcode.com/openharmony-tpc/flutter_flutter.git}"
FLUTTER_OHOS_TAG="${FLUTTER_OHOS_TAG:-3.44.9+ohos-1.0.0}"

SDK_CACHE_ROOT="${LEXIREAD_SDK_CACHE:-$HOME/.cache/lexiread/sdks}"
DEVECO_CONTENTS="${DEVECO_CONTENTS:-/Applications/DevEco-Studio.app/Contents}"

if [[ -z "${FLUTTER_OHOS_HOME:-}" ]]; then
  FLUTTER_OHOS_HOME="$SDK_CACHE_ROOT/flutter-ohos-$FLUTTER_OHOS_TAG"
  if [[ ! -x "$FLUTTER_OHOS_HOME/bin/flutter" ]]; then
    mkdir -p "$SDK_CACHE_ROOT"
    if [[ -x "/tmp/flutter_ohos/bin/flutter" ]] && \
       [[ "$(git -C /tmp/flutter_ohos describe --tags --exact-match 2>/dev/null || true)" == "$FLUTTER_OHOS_TAG" ]]; then
      echo ">>> Migrating OHOS Flutter $FLUTTER_OHOS_TAG into persistent cache: $FLUTTER_OHOS_HOME"
      mv /tmp/flutter_ohos "$FLUTTER_OHOS_HOME"
    else
      echo ">>> Cloning OpenHarmony Flutter $FLUTTER_OHOS_TAG into $FLUTTER_OHOS_HOME..."
      git clone --depth 1 -b "$FLUTTER_OHOS_TAG" "$FLUTTER_OHOS_REPO" "$FLUTTER_OHOS_HOME"
    fi
  fi
fi

if [[ ! -x "$FLUTTER_OHOS_HOME/bin/flutter" ]]; then
  echo "ERROR: OpenHarmony Flutter SDK not found at $FLUTTER_OHOS_HOME" >&2
  echo "Clone it first: git clone --depth 1 -b $FLUTTER_OHOS_TAG $FLUTTER_OHOS_REPO $FLUTTER_OHOS_HOME" >&2
  exit 1
fi

export DEVECO_SDK_HOME="$DEVECO_CONTENTS/sdk"
export JAVA_HOME="$DEVECO_CONTENTS/jbr/Contents/Home"
export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$SDK_CACHE_ROOT/xdg-ohos}"
mkdir -p "$XDG_CONFIG_HOME"
export PUB_HOSTED_URL="${PUB_HOSTED_URL:-https://pub.flutter-io.cn}"
export FLUTTER_STORAGE_BASE_URL="${FLUTTER_STORAGE_BASE_URL:-https://storage.flutter-io.cn}"
export PATH="$FLUTTER_OHOS_HOME/bin:$JAVA_HOME/bin:$DEVECO_CONTENTS/tools/ohpm/bin:$DEVECO_CONTENTS/tools/hvigor/bin:$DEVECO_CONTENTS/tools/node/bin:$PATH"

cd "$APP_DIR"
cp ohos/pubspec_overrides.ohos.yaml pubspec_overrides.yaml
trap 'rm -f "$APP_DIR/pubspec_overrides.yaml"' EXIT

HAP_DIR="$APP_DIR/ohos/entry/build/default/outputs/default"
rm -f "$HAP_DIR"/*.hap

flutter pub get
# Allow unsigned HAP builds when DevEco signingConfigs are not configured yet,
# while still failing hard if Hvigor fails to emit a fresh .hap artifact.
flutter build hap "--$MODE" || true

if ! ls "$HAP_DIR"/*.hap >/dev/null 2>&1; then
  echo "ERROR: No .hap artifact produced under $HAP_DIR" >&2
  exit 1
fi

echo ""
echo "Built HarmonyOS HAP artifact(s):"
ls -lh "$HAP_DIR"/*.hap
