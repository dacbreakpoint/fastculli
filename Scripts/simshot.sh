#!/bin/bash
# Look at the app without a phone in hand: build it, run it on a simulator and save a screenshot.
#
#   Scripts/simshot.sh pull [dir]                  copy the app's database off the connected iPhone
#   Scripts/simshot.sh [-s db.sqlite] [-o out.png] [-w seconds] [-d "device name"] [-n] [-- launch args]
#
# The app launches in its UI-test mode (the in-process fake Immich server, a throwaway database
# and settings), so it never touches a real server. With -s it starts from a copy of the given
# database — the one `pull` fetched — so Home shows a real library's months, culled state and
# hearts; automatic counting and syncing stay off so the fake does not overwrite them. That
# database stays wherever you put it; nothing personal enters the repo.
#
# -n skips the build and reuses the last one. Extra launch arguments go after `--`, for
# example `-- -FastCulliServerDown` for the connection banner.
set -euo pipefail
cd "$(dirname "$0")/.."

BUNDLE="${FASTCULLI_BUNDLE_ID:-com.dacbreakpoint.fastculli}"
DEVICE="${SIMSHOT_DEVICE:-iPhone 17 Pro}"
DERIVED=".derived"
OUT=".derived/simshot/home.png"
WAIT=6
SEED=""
BUILD=1

if [ "${1:-}" = "pull" ]; then
  dir="${2:-.derived/simshot}"
  mkdir -p "$dir"
  udid="${FASTCULLI_PHONE_UDID:-}"
  if [ -z "$udid" ]; then
    json="$(mktemp)"
    xcrun devicectl list devices --json-output "$json" >/dev/null 2>&1
    udid="$(python3 - "$json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
for device in data.get("result", {}).get("devices", []):
    hardware = device.get("hardwareProperties", {})
    if hardware.get("reality") == "physical" and hardware.get("deviceType") == "iPhone":
        print(hardware["udid"]); break
PY
)"
    rm -f "$json"
  fi
  if [ -z "$udid" ]; then echo "no iPhone connected; set FASTCULLI_PHONE_UDID" >&2; exit 1; fi
  for name in fastculli.sqlite fastculli.sqlite-wal; do
    xcrun devicectl device copy from --device "$udid" --domain-type appDataContainer \
      --domain-identifier "$BUNDLE" --source "Library/Application Support/$name" \
      --destination "$dir/$name" >/dev/null 2>&1 || true
  done
  [ -f "$dir/fastculli.sqlite" ] || { echo "could not copy the database off $udid" >&2; exit 1; }
  echo "$dir/fastculli.sqlite"
  exit 0
fi

while [ $# -gt 0 ]; do
  case "$1" in
    -s) SEED="$2"; shift 2 ;;
    -o) OUT="$2"; shift 2 ;;
    -w) WAIT="$2"; shift 2 ;;
    -d) DEVICE="$2"; shift 2 ;;
    -n) BUILD=0; shift ;;
    --) shift; break ;;
    *) echo "unknown option $1" >&2; exit 1 ;;
  esac
done

# The simulator: one with this name, a booted one first.
UDID="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
name = sys.argv[1]
devices = [d for runtime in json.load(sys.stdin)["devices"].values() for d in runtime if d["name"] == name]
devices.sort(key=lambda d: d["state"] != "Booted")
print(devices[0]["udid"] if devices else "")
' "$DEVICE")"
[ -n "$UDID" ] || { echo "no simulator named '$DEVICE'" >&2; exit 1; }

if [ "$BUILD" = 1 ]; then
  log="$(mktemp)"
  if ! xcodebuild -scheme FastCulli -destination "platform=iOS Simulator,id=$UDID" \
      -derivedDataPath "$DERIVED" -configuration Debug build -quiet >"$log" 2>&1; then
    grep -E "error:" "$log" | head -20 >&2
    rm -f "$log"
    exit 1
  fi
  rm -f "$log"
fi
APP="$DERIVED/Build/Products/Debug-iphonesimulator/FastCulli.app"
[ -d "$APP" ] || { echo "no build at $APP" >&2; exit 1; }

xcrun simctl boot "$UDID" >/dev/null 2>&1 || true
xcrun simctl bootstatus "$UDID" -b >/dev/null
xcrun simctl install "$UDID" "$APP"

ARGS=(-FastCulliUITest)
if [ -n "$SEED" ]; then
  SEED="$(cd "$(dirname "$SEED")" && pwd)/$(basename "$SEED")"
  ARGS+=(-FastCulliNoAutoSync -FastCulliNoAutoCount -FastCulliSeedDatabase "$SEED")
fi
xcrun simctl launch --terminate-running-process "$UDID" "$BUNDLE" "${ARGS[@]}" "$@" >/dev/null
sleep "$WAIT"

mkdir -p "$(dirname "$OUT")"
xcrun simctl io "$UDID" screenshot --type png "$OUT" >/dev/null 2>&1
echo "$OUT"
