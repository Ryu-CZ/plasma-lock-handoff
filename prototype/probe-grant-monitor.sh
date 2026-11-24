#!/usr/bin/env bash
# Observe only synthetic FD traffic on private disposable buses.
set -euo pipefail
umask 077
src=$(cd "$(dirname -- "$0")" && pwd)
tmp=$(mktemp -d)
bus_pids=()
monitor_pid=
cleanup() {
    if [[ -n $monitor_pid ]]; then kill "$monitor_pid" 2>/dev/null || :; wait "$monitor_pid" || :; fi
    for pid in "${bus_pids[@]}"; do kill "$pid" 2>/dev/null || :; wait "$pid" || :; done
    rm -rf -- "$tmp"
}
trap cleanup EXIT

"$(pkg-config --variable=libexecdir Qt6Core)/moc" "$src/probe-grant-callback.cpp" -o "$tmp/probe-grant-callback.moc"
c++ -std=c++20 -fPIC -Wall -Wextra -Werror -I"$tmp" "$src/probe-grant-callback.cpp" \
    -o "$tmp/probe" $(pkg-config --cflags --libs Qt6DBus)

for backend in daemon broker; do
    address="unix:path=$tmp/$backend"
    if [[ $backend == daemon ]]; then
        dbus-daemon --session --nofork --nopidfile --address="$address" >"$tmp/$backend.log" 2>&1 &
    else
        # The launcher needs a control bus. Give it another disposable daemon,
        # not the host user bus.
        systemd-socket-activate --listen="$tmp/$backend" \
            --setenv="DBUS_SESSION_BUS_ADDRESS=unix:path=$tmp/daemon" \
            --setenv="XDG_RUNTIME_DIR=$tmp" \
            dbus-broker-launch --scope user >"$tmp/$backend.log" 2>&1 &
    fi
    bus_pids+=("$!")
    for ((i=0; i<100; ++i)); do
        [[ ! -S $tmp/$backend ]] || break
        sleep 0.05
    done
    if [[ ! -S $tmp/$backend ]]; then
        tail -20 "$tmp/$backend.log" >&2
        exit 1
    fi
    LC_ALL=C stdbuf -oL -eL busctl --address="$address" \
        --match="type='method_call',interface='org.example.GrantProbe',member='deliver'" \
        --limit-messages=4 monitor >"$tmp/monitor.log" 2>&1 &
    monitor_pid=$!
    for ((i=0; i<100; ++i)); do
        grep -q 'Monitoring bus message stream' "$tmp/monitor.log" && break
        kill -0 "$monitor_pid" 2>/dev/null || break
        sleep 0.05
    done
    if ! grep -q 'Monitoring bus message stream' "$tmp/monitor.log"; then
        tail -n 20 "$tmp/monitor.log" "$tmp/$backend.log" >&2
        exit 1
    fi
    echo "=== dbus-$backend ==="
    if ! DBUS_SESSION_BUS_ADDRESS="$address" "$tmp/probe"; then
        tail -n 40 "$tmp/monitor.log" "$tmp/$backend.log" >&2
        exit 1
    fi
    for ((i=0; i<100; ++i)); do
        kill -0 "$monitor_pid" 2>/dev/null || break
        sleep 0.05
    done
    if kill -0 "$monitor_pid" 2>/dev/null; then
        echo "Monitor did not receive all four synthetic calls" >&2
        tail -40 "$tmp/monitor.log" >&2
        exit 1
    fi
    wait "$monitor_pid"
    monitor_pid=
    count=$(grep -Ec '^[[:space:]]+UNIX_FD [0-9]+;' "$tmp/monitor.log" || :)
    printf 'Monitor received %s Unix descriptors\n' "$count"
    [[ $count == 4 ]]
done
