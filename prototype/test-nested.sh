#!/usr/bin/env bash
set -eu

tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
mkdir -m 700 "$tmp"/{runtime,config,cache,data,state}

export HANDOFF_PROTOTYPE
HANDOFF_PROTOTYPE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
export XDG_RUNTIME_DIR="$tmp/runtime" XDG_CONFIG_HOME="$tmp/config"
export XDG_CACHE_HOME="$tmp/cache" XDG_DATA_HOME="$tmp/data" XDG_STATE_HOME="$tmp/state"
export QSG_RHI_BACKEND=opengl
export QML_TEST_RUNNER="${QML_TEST_RUNNER:-/usr/lib/qt6/bin/qmltestrunner}"
test -x "$QML_TEST_RUNNER" || { echo "Set QML_TEST_RUNNER to the Qt 6 qmltestrunner executable" >&2; exit 1; }
unset WAYLAND_DISPLAY WAYLAND_SOCKET DISPLAY SESSION_MANAGER

cat >"$tmp/session" <<'EOF'
#!/bin/sh
test "${WAYLAND_DISPLAY##*/}" = handoff-test || exit 99
"$QML_TEST_RUNNER" -platform wayland -input "$HANDOFF_PROTOTYPE"
echo "$?" >"$XDG_RUNTIME_DIR/result"
EOF
chmod +x "$tmp/session"

# Only the Qt Quick test client runs; no real locker or desktop is started.
timeout -k 2 15 dbus-run-session -- kwin_wayland --virtual --socket handoff-test \
    --no-kactivities --no-lockscreen --exit-with-session "$tmp/session"
# KWin exits when the client exits; check the client's status separately.
test -f "$XDG_RUNTIME_DIR/result" || { echo "Nested test did not run" >&2; exit 1; }
exit "$( < "$XDG_RUNTIME_DIR/result" )"
