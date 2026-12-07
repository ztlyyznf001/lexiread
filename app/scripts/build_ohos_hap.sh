#!/usr/bin/env bash
set -euo pipefail

# Build a HarmonyOS (OpenHarmony) .hap package for LexiRead using the
# OpenHarmony-SIG Flutter SDK (oh-3.44.9-release) and DevEco Studio toolchain.
#
# Usage:
#   FLUTTER_OHOS_HOME=/tmp/flutter_ohos ./scripts/build_ohos_hap.sh [release|debug]

MODE="${1:-release}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

FLUTTER_OHOS_HOME="${FLUTTER_OHOS_HOME:-/tmp/flutter_ohos}"
DEVECO_CONTENTS="${DEVECO_CONTENTS:-/Applications/DevEco-Studio.app/Contents}"

if [[ ! -x "$FLUTTER_OHOS_HOME/bin/flutter" ]]; then
  echo "ERROR: OpenHarmony Flutter SDK not found at $FLUTTER_OHOS_HOME" >&2
  echo "Clone it first: git clone --depth 1 -b oh-3.44.9-release https://gitcode.com/openharmony-tpc/flutter_flutter.git $FLUTTER_OHOS_HOME" >&2
  exit 1
fi

export DEVECO_SDK_HOME="$DEVECO_CONTENTS/sdk"
export JAVA_HOME="$DEVECO_CONTENTS/jbr/Contents/Home"
export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-/tmp/lexiread_flutter_ohos_cfg}"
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
