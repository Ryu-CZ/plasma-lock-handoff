#!/usr/bin/env bash
# Run only inside the disposable Fedora KDE guest, as its graphical user.
set -euo pipefail

if [[ $(< /sys/class/dmi/id/product_name) != plasma-handoff-guest ]]; then
    echo "Refusing to restart Plasma outside the disposable guest" >&2
    exit 2
fi

probe_dir=$(dirname -- "$0")
peer="$probe_dir/peer"
export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"
shell_service=plasma-plasmashell.service
kwin_service=plasma-kwin_wayland.service

anchor=$("$peer" --manager-anchor org.freedesktop.systemd1)
printf 'User manager anchor: %s\n' "$anchor"
if "$peer" --manager-anchor org.kde.plasmashell; then
    echo 'Accepted the managed shell as the user manager' >&2
    exit 1
else
    [[ $? == 3 ]]
fi

wrapper=$("$peer" org.kde.KWinWrapper)
compositor=$("$peer" org.kde.KWin)
before=$("$peer" org.kde.plasmashell)
read -r wrapper_owner wrapper_pid wrapper_unit wrapper_main wrapper_epoch <<<"$wrapper"
read -r compositor_owner compositor_pid compositor_unit compositor_main compositor_epoch <<<"$compositor"
read -r old_owner old_pid old_unit old_main old_epoch <<<"$before"

wayland_display=$(systemctl --user show-environment | grep -m1 '^WAYLAND_DISPLAY=')
check_wayland_peer() {
    local report
    report=$(env -u WAYLAND_SOCKET "$wayland_display" "$peer" --wayland-peer)
    printf 'Wayland: %s\n' "$report"
    [[ $report == "wayland-peer $wrapper_pid $kwin_service $wrapper_main $compositor_epoch" ]]
}

printf 'Wrapper: %s\nCompositor: %s\nShell before: %s\n' "$wrapper" "$compositor" "$before"
[[ $wrapper_unit == "$kwin_service" && $compositor_unit == "$kwin_service" ]]
[[ $wrapper_pid == "$wrapper_main" && $wrapper_pid == "$compositor_main" ]]
[[ $wrapper_pid != "$compositor_pid" && $wrapper_owner != "$compositor_owner" ]]
[[ $wrapper_epoch == "$compositor_epoch" && $wrapper_epoch != 00000000000000000000000000000000 ]]
[[ $old_unit == "$shell_service" && $old_pid == "$old_main" && $old_epoch != 00000000000000000000000000000000 ]]

check_wayland_peer
env -u WAYLAND_SOCKET "$wayland_display" "$probe_dir/resolver" --resolve
dbus-run-session -- "$probe_dir/resolver" --expect-denied
systemctl --user restart "$shell_service"
after=$("$peer" org.kde.plasmashell)
read -r new_owner new_pid new_unit new_main new_epoch <<<"$after"
printf 'Shell after: %s\n' "$after"
[[ $new_unit == "$shell_service" && $new_pid == "$new_main" && $new_epoch != 00000000000000000000000000000000 ]]
[[ $new_owner != "$old_owner" && $new_pid != "$old_pid" && $new_epoch != "$old_epoch" ]]
if "$peer" "$old_owner"; then
    echo "Retired shell bus owner still resolves" >&2
    exit 1
fi
[[ $("$peer" org.kde.KWin) == "$compositor" ]]
check_wayland_peer
env -u WAYLAND_SOCKET "$wayland_display" "$probe_dir/resolver" --resolve
[[ $("$peer" --manager-anchor org.freedesktop.systemd1) == "$anchor" ]]
echo 'Managed Plasma restart identity probe passed'
