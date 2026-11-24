#!/usr/bin/env bash
set -eu

if [[ $# != 2 ]]; then
    echo "Usage: $0 <KWin build bin directory> <compiled probe-wayland-peer>" >&2
    exit 2
fi
kwin_bin=$(realpath -- "$1")
probe=$(realpath -- "$2")
test -x "$kwin_bin/kwin_wayland_wrapper"
test -x "$kwin_bin/kwin_wayland"
test -x "$probe"

tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
mkdir -m 700 "$tmp"/{runtime,config,cache,data,state}
export HOME="$tmp" XDG_RUNTIME_DIR="$tmp/runtime" XDG_CONFIG_HOME="$tmp/config"
export XDG_CACHE_HOME="$tmp/cache" XDG_DATA_HOME="$tmp/data" XDG_STATE_HOME="$tmp/state"
export DBUS_SYSTEM_BUS_ADDRESS="unix:path=$tmp/no-bus" QT_NO_XDG_DESKTOP_PORTAL=1
export PATH="$kwin_bin:$PATH"
unset WAYLAND_DISPLAY WAYLAND_SOCKET DISPLAY SESSION_MANAGER NOTIFY_SOCKET WATCHDOG_USEC
ulimit -c 0

# No host service activation on this bus.
printf '%s\n' '<busconfig><type>session</type><listen>unix:tmpdir=/tmp</listen>' \
    '<policy context="default"><allow send_destination="*"/><allow receive_sender="*"/><allow own="*"/></policy></busconfig>' >"$tmp/bus.conf"

timeout -k 3 15 dbus-run-session --config-file="$tmp/bus.conf" -- bash -ec '
kwin_wayland_wrapper --virtual >"$HOME/wrapper.log" 2>&1 &
wrapper=$!
trap "kill $wrapper 2>/dev/null || :; wait $wrapper || :" EXIT
for ((i=0; i<50; i++)); do
    if busctl --user status org.kde.KWin >/dev/null 2>&1; then
        break
    fi
    sleep 0.1
done
sockets=("$XDG_RUNTIME_DIR"/wayland-*)
wayland=
for path in "${sockets[@]}"; do
    if [[ -S "$path" ]]; then
        test -z "$wayland"
        wayland="$path"
    fi
done
test -n "$wayland"
for service in org.kde.KWinWrapper org.kde.KWin; do
    credentials=$(busctl --user call org.freedesktop.DBus /org/freedesktop/DBus \
        org.freedesktop.DBus GetConnectionCredentials s "$service")
    printf "%s: %s\n" "$service" "$credentials"
    [[ "$credentials" == *\"ProcessFD\"\ h\ * ]]
done
export QT_QPA_PLATFORM=wayland WAYLAND_DISPLAY="$wayland"
"$1" "$wrapper"
status=0
"$1" "$$" || status=$?
if [[ "$status" != 3 ]]; then
    echo "Expected peer mismatch, got exit status $status" >&2
    exit 1
fi
echo "Rejected a different process as the Wayland peer"
' bash "$probe" || {
    tail -25 "$tmp/wrapper.log" >&2
    exit 1
}
