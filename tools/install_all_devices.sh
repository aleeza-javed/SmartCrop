#!/usr/bin/env bash
# Build (if needed) and install SmartCrop on every authorized ADB device.
# Works with USB phones, wireless-debugging phones, and emulators.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PKG="com.smartcrop.smart_crop"
ACTIVITY="$PKG/.MainActivity"

VARIANT="release"
CUSTOM_APK=""
FORCE_BUILD=0
LAUNCH=1

usage() {
  cat <<'EOF'
Usage: tools/install_all_devices.sh [options]

Options:
  --release         Use/build the release APK (default).
  --debug           Use/build the debug APK.
  --apk PATH        Install an existing APK instead of building one.
  --build           Force a rebuild even if the APK already exists.
  --no-launch       Install only; do not open the app.
  -h, --help        Show this help.

Examples:
  tools/install_all_devices.sh
  tools/install_all_devices.sh --debug --build
  tools/install_all_devices.sh --apk build/app/outputs/flutter-apk/app-release.apk

For live development on all connected devices, Flutter supports:
  flutter run -d all
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --release) VARIANT="release" ;;
    --debug) VARIANT="debug" ;;
    --apk)
      [[ $# -ge 2 ]] || { echo "error: --apk needs a path" >&2; exit 2; }
      CUSTOM_APK="$2"
      shift
      ;;
    --build) FORCE_BUILD=1 ;;
    --no-launch) LAUNCH=0 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "error: unknown option $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

command -v adb >/dev/null 2>&1 || {
  echo "error: adb not found. Install Android platform-tools and retry." >&2
  exit 1
}

if [[ -n "$CUSTOM_APK" ]]; then
  APK="$CUSTOM_APK"
  [[ -f "$APK" ]] || { echo "error: APK not found: $APK" >&2; exit 1; }
else
  APK="$ROOT/build/app/outputs/flutter-apk/app-$VARIANT.apk"
  if [[ $FORCE_BUILD -eq 1 || ! -f "$APK" ]]; then
    command -v flutter >/dev/null 2>&1 || {
      echo "error: flutter not found and no APK to install." >&2
      exit 1
    }
    echo "==> Building $VARIANT APK"
    (cd "$ROOT" && flutter build apk --"$VARIANT")
  fi
fi

echo "==> APK: $APK"
echo "==> Devices"
adb start-server >/dev/null
adb devices -l

DEVICES="$(adb devices | awk 'NR > 1 && NF >= 2 && $2 == "device" { print $1 }')"
if [[ -z "$DEVICES" ]]; then
  echo
  echo "No authorized devices found." >&2
  echo "  - Connect a phone by USB and accept the debugging prompt, or" >&2
  echo "  - enable Wireless debugging, then run:" >&2
  echo "      adb mdns services" >&2
  echo "      adb pair <IP>:<PAIR_PORT>   # first time only" >&2
  echo "      adb connect <IP>:<DEBUG_PORT>" >&2
  echo "  - or start an emulator: flutter emulators --launch <id>" >&2
  exit 1
fi

FAILED=0
INSTALLED=0
while IFS= read -r serial; do
  [[ -n "$serial" ]] || continue
  echo
  echo "==> $serial"
  if adb -s "$serial" install -r -d "$APK"; then
    INSTALLED=$((INSTALLED + 1))
    if [[ $LAUNCH -eq 1 ]]; then
      if adb -s "$serial" shell am start -W -n "$ACTIVITY" >/dev/null 2>&1; then
        echo "    launched"
      else
        echo "    installed; launch failed (open the app manually)" >&2
      fi
    fi
  else
    echo "    install failed" >&2
    FAILED=$((FAILED + 1))
  fi
done <<< "$DEVICES"

echo
if [[ $FAILED -gt 0 ]]; then
  echo "Installed on $INSTALLED device(s); $FAILED failed." >&2
  exit 1
fi
echo "Installed on $INSTALLED device(s)."
