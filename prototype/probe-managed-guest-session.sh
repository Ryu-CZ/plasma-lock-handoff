#!/bin/bash
set -euo pipefail
[[ $(< /sys/class/dmi/id/product_name) == plasma-handoff-arch-guest ]]
# The serial debug shell can appear before boot tmpfiles and PAM admission.
for ((i=0; i<100; ++i)); do
    systemctl is-active --quiet multi-user.target && [[ ! -e /run/nologin ]] && break
    sleep 0.1
done
systemctl is-active --quiet multi-user.target
[[ ! -e /run/nologin ]]
id probe &>/dev/null || useradd -m -s /bin/bash probe
if [[ ! -c /dev/udmabuf && -r /sys/class/misc/udmabuf/dev ]]; then
    IFS=: read -r major minor </sys/class/misc/udmabuf/dev
    mknod /dev/udmabuf c "$major" "$minor"
fi
test -c /dev/udmabuf
chgrp render /dev/udmabuf
chmod 0660 /dev/udmabuf
usermod -aG render,video probe
uid=$(id -u probe)
systemctl start dbus.socket systemd-user-sessions.service
if [[ ! -f /opt/probe/test-display-manager ]]; then
    loginctl enable-linger probe
fi
if [[ ! -f /opt/probe/test-display-manager ]] && ! systemctl start "user@$uid.service"; then
    journalctl --no-pager -n 30 -u "user@$uid.service" -u "user-runtime-dir@$uid.service"
    exit 1
fi
user() { runuser -u probe -- env XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" "$@"; }

mkdir -p /home/probe/.config/systemd/user/{plasma-kwin_wayland,plasma-plasmashell}.service.d
kwin=/home/probe/.config/systemd/user/plasma-kwin_wayland.service.d/probe.conf
shell=/home/probe/.config/systemd/user/plasma-plasmashell.service.d/probe.conf
printf '%s\n' '[Service]' 'ExecStart=' 'ExecStart=/opt/probe/bin/kwin_wayland_wrapper --virtual --width 1280 --height 1024 --output-count 2' \
    'Environment=KWIN_EXPERIMENTAL_MANAGED_LOCK_WALLPAPER=1 KWIN_TEST_MANAGED_WALLPAPER_TRACE=1 KSCREENLOCKER_EXPERIMENTAL_WALLPAPER_UNDERLAY=1' \
    'Environment=PATH=/opt/probe/bin:/usr/bin LD_LIBRARY_PATH=/opt/probe/lib KWIN_DRM_DEVICES=/dev/udmabuf LIBGL_ALWAYS_SOFTWARE=1' >"$kwin"
if [[ -f /opt/probe/test-display-manager-ungated ]]; then
    printf '%s\n' 'Environment=KWIN_TEST_MANAGED_WALLPAPER_UNGATED=1' >>"$kwin"
else
    printf '%s\n' 'Environment=KWIN_TEST_MANAGED_WALLPAPER_FIRST_FRAME=1' >>"$kwin"
fi
if [[ -f /opt/probe/test-locked-revocation ]]; then
    printf '%s\n' 'Environment=KWIN_TEST_MANAGED_LOCKED_REVOCATION=1' >>"$kwin"
fi
if [[ -f /opt/probe/test-lookup-race ]]; then
    printf '%s\n' 'Environment=KWIN_TEST_MANAGED_LOOKUP_RACE=1' >>"$kwin"
fi
if [[ -f /opt/probe/test-subscribe-race ]]; then
    printf '%s\n' 'Environment=KWIN_TEST_MANAGED_SUBSCRIBE_RACE=1' >>"$kwin"
fi
if [[ -f /opt/probe/test-publish-retry ]]; then
    printf '%s\n' 'Environment=KWIN_TEST_MANAGED_PUBLISH_FAIL_ONCE=1' >>"$kwin"
fi
printf '%s\n' '[Service]' 'ExecStart=' 'ExecStart=/opt/probe/bin/plasmashell --no-respawn' \
    'Environment=PLASMA_EXPERIMENTAL_MANAGED_LOCK_WALLPAPER=1 QT_QPA_PLATFORM=wayland' \
    'Environment=LD_LIBRARY_PATH=/opt/probe/lib XDG_DATA_DIRS=/opt/probe/share:/usr/share' \
    'TimeoutStopSec=5s' 'Restart=no' >"$shell"
chown -R probe:probe /home/probe/.config
if [[ -f /opt/probe/test-display-manager-black || -f /opt/probe/test-display-manager-ungated ]]; then
    printf '%s\n' 'Environment=PLASMA_EXPERIMENTAL_MANAGED_LOCK_WALLPAPER=0' >>"$shell"
fi
if [[ -f /opt/probe/test-display-manager ]]; then
    # A prebuilt base guest can also be reused with a signed package payload.
    if [[ ! -x /usr/bin/plasmalogin ]]; then
        for pkg in /opt/probe/display-manager/*.pkg.tar.zst; do
            bsdtar -xpf "$pkg" -C / --exclude .PKGINFO --exclude .BUILDINFO --exclude .MTREE --exclude .INSTALL
        done
    fi
    systemd-sysusers plasmalogin.conf
    systemd-tmpfiles --create plasmalogin.conf
    systemctl daemon-reload
    printf '%s\n' '[Autologin]' 'User=probe' 'Session=plasma.desktop' 'Relogin=false' >/etc/plasmalogin.conf
    # QEMU stdvga needs a seat-tagged DRM device before the login manager starts.
    # Raw package extraction does not run the kernel's depmod hook.
    depmod -a
    modprobe bochs
    udevadm settle --timeout=5
    loginctl list-seats --no-pager
    loginctl show-seat seat0 -p CanGraphical
    systemctl start plasmalogin.service
    session=
    for ((i=0; i<100; ++i)); do
        session=$(loginctl show-user probe -p Display --value 2>/dev/null || :)
        if [[ -n $session ]] && user systemctl --user is-active --quiet plasma-workspace-wayland.target \
            && user systemctl --user is-active --quiet plasma-kwin_wayland.service \
            && user systemctl --user is-active --quiet plasma-plasmashell.service; then
            break
        fi
        sleep 0.2
    done
    journalctl --no-pager -n 40 -u plasmalogin.service
    [[ -n $session ]]
    loginctl show-session "$session" -p Name -p Type -p Class -p Service -p State
    [[ $(loginctl show-session "$session" -p Type --value) == wayland ]]
    [[ $(loginctl show-session "$session" -p Service --value) == plasmalogin-autologin ]]
    for unit in plasma-workspace-wayland.target plasma-kwin_wayland.service plasma-plasmashell.service; do
        user systemctl --user is-active "$unit"
    done
    for spec in 'plasma-kwin_wayland.service kwin_wayland_wrapper' 'plasma-plasmashell.service plasmashell'; do
        read -r unit exe <<<"$spec"
        pid=$(user systemctl --user show -p MainPID --value "$unit")
        [[ $(readlink "/proc/$pid/exe") == "/opt/probe/bin/$exe" ]]
        printf 'Guest patched unit: %s PID=%s exe=%s\n' "$unit" "$pid" "$exe"
    done
    echo ARCH_DISPLAY_MANAGER_WAYLAND_READY
else
    user systemctl --user daemon-reload
    user systemctl --user start plasma-kwin_wayland.service
    if ! user systemctl --user start plasma-plasmashell.service; then
        journalctl --no-pager -n 50 _SYSTEMD_USER_UNIT=plasma-plasmashell.service
        exit 1
    fi
fi
user systemctl --user show -p ActiveState -p MainPID -p InvocationID plasma-kwin_wayland.service plasma-plasmashell.service
display=$(user systemctl --user show-environment | grep '^WAYLAND_DISPLAY=')
user env "$display" /opt/probe/resolver --resolve
echo ARCH_MANAGED_DESKTOP_READY
wait_cache() {
    local pid=$1 logs
    for ((i=0; i<80; ++i)); do
        logs=$(journalctl --no-pager -o cat _SYSTEMD_USER_UNIT=plasma-kwin_wayland.service)
        if grep -Fq "Managed wallpaper cached: $pid \"Virtual-0\"" <<<"$logs" \
            && grep -Fq "Managed wallpaper cached: $pid \"Virtual-1\"" <<<"$logs"; then
            grep -F 'Managed wallpaper cached:' <<<"$logs" | tail -4
            return
        fi
        sleep 0.2
    done
    tail -30 <<<"$logs"
    journalctl --no-pager -n 30 _SYSTEMD_USER_UNIT=plasma-plasmashell.service
    return 1
}
old=$(user systemctl --user show -p MainPID --value plasma-plasmashell.service)
if [[ ! -f /opt/probe/test-display-manager-black && ! -f /opt/probe/test-display-manager-ungated ]]; then
    wait_cache "$old"
fi
if [[ -f /opt/probe/test-subscribe-race ]]; then
    # Both caches filled although KWin's monitor was invalidated with its
    # first systemd Subscribe still pending. Without recovery it never grants.
    logs=$(journalctl --no-pager -o cat _SYSTEMD_USER_UNIT=plasma-kwin_wayland.service)
    if ! grep -Fq 'Guest invalidating with Subscribe pending' <<<"$logs"; then
        echo 'Subscribe race was not injected' >&2
        exit 1
    fi
    echo ARCH_SUBSCRIBE_RACE_RECOVERED
    exit 0
fi
if [[ -f /opt/probe/test-publish-retry ]]; then
    # KWin refused its first managed publication; both caches filled anyway.
    logs=$(journalctl --no-pager -o cat _SYSTEMD_USER_UNIT=plasma-kwin_wayland.service)
    if ! grep -Fq 'Guest refusing first producer publication' <<<"$logs"; then
        echo 'Publication failure was not injected' >&2
        exit 1
    fi
    echo ARCH_PUBLISH_RETRY_RECOVERED
    exit 0
fi
if [[ -f /opt/probe/test-display-manager ]]; then
    user busctl --user call org.freedesktop.ScreenSaver /org/freedesktop/ScreenSaver org.freedesktop.ScreenSaver Lock
    for ((i=0; i<50; ++i)); do
        logs=$(journalctl --no-pager -o cat _SYSTEMD_USER_UNIT=plasma-kwin_wayland.service)
        grep -Fxq 'Guest key sent: locker=1 state=0' <<<"$logs" && break
        sleep 0.2
    done
    grep -E 'Guest (first locked|greeter above layer|key sent)' <<<"$logs"
    if [[ -f /opt/probe/test-display-manager-black ]]; then
        for output in Virtual-0 Virtual-1; do
            grep -Fxq "Guest first locked fallback: \"$output\" black=true" <<<"$logs"
        done
        if grep -Fq 'Managed wallpaper cached:' <<<"$logs"; then exit 1; fi
    elif [[ -f /opt/probe/test-display-manager-ungated ]]; then
        if grep -Eq 'Guest first locked presentation:|Managed wallpaper cached:' <<<"$logs"; then exit 1; fi
        echo 'Guest ungated lock: publisher disabled, no cache'
    else
        for output in Virtual-0 Virtual-1; do
            grep -Fxq "Guest first locked presentation: \"$output\" match=true desktopFocus=false" <<<"$logs"
            grep -Fx "Guest unlocked desktop surface admitted: \"$output\"" <<<"$logs"
        done
        if grep -F 'Guest locked desktop surface admitted:' <<<"$logs"; then exit 1; fi
        echo 'Guest locked render: no desktop surfaces admitted'
    fi
    [[ $(grep -Fxc 'Guest greeter above layer: 1' <<<"$logs") == 2 ]]
    for state in 0 1; do
        grep -Fxq "Guest key sent: locker=1 state=$state" <<<"$logs"
    done
    if grep -Fq 'Guest key sent: locker=0' <<<"$logs"; then exit 1; fi
    [[ $(user busctl --user call org.freedesktop.ScreenSaver /org/freedesktop/ScreenSaver org.freedesktop.ScreenSaver GetActive) == 'b true' ]]
    echo ARCH_DISPLAY_MANAGER_HANDOFF_LOCKED
    exit 0
fi
if [[ -f /opt/probe/test-locked-revocation ]]; then
    user busctl --user call org.freedesktop.ScreenSaver /org/freedesktop/ScreenSaver org.freedesktop.ScreenSaver Lock
    for ((i=0; i<30; ++i)); do
        logs=$(journalctl --no-pager -o cat _SYSTEMD_USER_UNIT=plasma-kwin_wayland.service)
        grep -Fxq 'Guest first locked presentation: "Virtual-0" match=true desktopFocus=false' <<<"$logs" \
            && grep -Fxq 'Guest first locked presentation: "Virtual-1" match=true desktopFocus=false' <<<"$logs" && break
        sleep 0.2
    done
    for output in Virtual-0 Virtual-1; do
        grep -Fx "Guest first locked presentation: \"$output\" match=true desktopFocus=false" <<<"$logs"
    done
    user systemctl --user restart --no-block plasma-plasmashell.service
    for ((i=0; i<50; ++i)); do
        logs=$(journalctl --no-pager -o cat _SYSTEMD_USER_UNIT=plasma-kwin_wayland.service)
        grep -Fxq 'Guest locked revocation underlay: "Virtual-0" black=true' <<<"$logs" \
            && grep -Fxq 'Guest locked revocation underlay: "Virtual-1" black=true' <<<"$logs" && break
        sleep 0.2
    done
    grep -Fx "Managed wallpaper producer retired: $old" <<<"$logs"
    for output in Virtual-0 Virtual-1; do
        grep -Fx "Guest locked revocation underlay: \"$output\" black=true" <<<"$logs"
    done
    if grep -Fq 'Guest greeter above layer:' <<<"$logs"; then
        echo 'Greeter mapped before isolated underlay inspection' >&2
        exit 1
    fi
    [[ $(user busctl --user call org.freedesktop.ScreenSaver /org/freedesktop/ScreenSaver org.freedesktop.ScreenSaver GetActive) == 'b true' ]]
    echo ARCH_LOCKED_REVOCATION_BLACK
    exit 0
fi
if [[ -f /opt/probe/test-system-bus-loss ]]; then
    # Cut the system bus without touching the Wayland connection or user bus.
    broker=$(systemctl show -p Id --value dbus.service)
    systemctl is-active --quiet "$broker"
    systemctl mask --runtime dbus.socket "$broker"
    systemctl stop dbus.socket
    start=$SECONDS
    systemctl kill --kill-whom=all --signal=SIGKILL "$broker"
    for ((i=0; i<20; ++i)); do
        logs=$(journalctl --no-pager -o cat _SYSTEMD_USER_UNIT=plasma-kwin_wayland.service)
        grep -Fxq "Managed wallpaper producer retired: $old" <<<"$logs" && break
        sleep 0.2
    done
    grep -Fx "Managed wallpaper producer retired: $old" <<<"$logs"
    echo "Guest retirement observed after $((SECONDS - start)) whole seconds"
    if timeout 2 busctl --system list >/dev/null; then
        echo 'System bus still responds after broker kill' >&2
        exit 1
    fi
    [[ $(user systemctl --user show -p MainPID --value plasma-plasmashell.service) == "$old" ]]
    user busctl --user call org.freedesktop.ScreenSaver /org/freedesktop/ScreenSaver org.freedesktop.ScreenSaver Lock
    for ((i=0; i<40; ++i)); do
        logs=$(journalctl --no-pager -o cat _SYSTEMD_USER_UNIT=plasma-kwin_wayland.service)
        grep -Fxq 'Guest first locked fallback: "Virtual-0" black=true' <<<"$logs" \
            && grep -Fxq 'Guest first locked fallback: "Virtual-1" black=true' <<<"$logs" && break
        sleep 0.2
    done
    grep -E 'Guest first locked (fallback|presentation)' <<<"$logs" || :
    for output in Virtual-0 Virtual-1; do
        grep -Fxq "Guest first locked fallback: \"$output\" black=true" <<<"$logs"
        grep -Fxq "Guest first locked presentation: \"$output\" match=false desktopFocus=false" <<<"$logs"
    done
    [[ $(user busctl --user call org.freedesktop.ScreenSaver /org/freedesktop/ScreenSaver org.freedesktop.ScreenSaver GetActive) == 'b true' ]]
    echo ARCH_SYSTEM_BUS_LOSS_LOCKED_BLACK
    exit 0
fi
if [[ -f /opt/probe/test-lookup-race ]]; then
    new=$old
    for ((i=0; i<30; ++i)); do
        logs=$(journalctl --no-pager -o cat _SYSTEMD_USER_UNIT=plasma-kwin_wayland.service)
        grep -Fxq "Guest holding resolved lookup: $old" <<<"$logs" && break
        sleep 0.2
    done
    grep -Fx "Guest holding resolved lookup: $old" <<<"$logs"
else
    user systemctl --user restart plasma-plasmashell.service
    new=$(user systemctl --user show -p MainPID --value plasma-plasmashell.service)
    [[ $old != "$new" && $new != 0 ]]
    wait_cache "$new"
    journalctl --no-pager -o cat _SYSTEMD_USER_UNIT=plasma-kwin_wayland.service > /tmp/probe-kwin-restart.log
    awk -v old="$old" -v new="$new" '
        $0 == "Managed wallpaper producer retired: " old { retired = 1; print }
        index($0, "Managed wallpaper cached: " new " ") && retired { renewed = 1 }
        END { exit !renewed }
    ' /tmp/probe-kwin-restart.log
fi
# Exercise a real KDE name replacement from a different user unit.
user systemd-run --user --unit=wallpaper-unmanaged-replacement \
    --setenv="$display" --setenv=LD_LIBRARY_PATH=/opt/probe/lib \
    --setenv=XDG_DATA_DIRS=/opt/probe/share:/usr/share --setenv=QT_QPA_PLATFORM=wayland \
    --setenv=PLASMA_EXPERIMENTAL_MANAGED_LOCK_WALLPAPER=1 \
    --property=TimeoutStopSec=5s /opt/probe/bin/plasmashell --replace --no-respawn
foreign=$(user systemctl --user show -p MainPID --value wallpaper-unmanaged-replacement.service)
[[ $foreign != "$new" && $foreign != 0 ]]
owner_pid() {
    user busctl --user call org.freedesktop.DBus /org/freedesktop/DBus \
        org.freedesktop.DBus GetConnectionUnixProcessID s org.kde.plasmashell
}
for ((i=0; i<60; ++i)); do
    [[ $(owner_pid 2>/dev/null) != "u $foreign" ]] || break
    sleep 0.2
done
[[ $(owner_pid) == "u $foreign" ]]
sleep 4
[[ $(owner_pid) == "u $foreign" ]]
user env "$display" /opt/probe/resolver --expect-denied
logs=$(journalctl --no-pager -o cat _SYSTEMD_USER_UNIT=plasma-kwin_wayland.service)
grep -Fx "Managed wallpaper producer retired: $new" <<<"$logs"
if grep -Fq "Managed wallpaper cached: $foreign " <<<"$logs"; then
    echo 'Cache accepted from unmanaged primary bus owner' >&2
    exit 1
fi
echo ARCH_UNMANAGED_OWNER_DENIED
if [[ -f /opt/probe/test-lookup-race ]]; then
    awk -v old="$old" '
        $0 == "Guest holding resolved lookup: " old { held = 1 }
        held && $0 == "Guest shell owner changed with lookup pending" { changed = 1; print }
        changed && $0 == "Guest stale lookup discarded: " old { discarded = 1; print }
        discarded && index($0, "Managed wallpaper cached: " old " ") { late = 1 }
        END { exit (!discarded || late) }
    ' <<<"$logs"
fi
user systemctl --user stop wallpaper-unmanaged-replacement.service
user systemctl --user restart plasma-plasmashell.service
new=$(user systemctl --user show -p MainPID --value plasma-plasmashell.service)
[[ $new != "$foreign" && $new != 0 ]]
wait_cache "$new"

user busctl --user call org.freedesktop.ScreenSaver /org/freedesktop/ScreenSaver org.freedesktop.ScreenSaver Lock
for ((i=0; i<50; ++i)); do
    if [[ $(user busctl --user call org.freedesktop.ScreenSaver /org/freedesktop/ScreenSaver org.freedesktop.ScreenSaver GetActive) == 'b true' ]]; then
        echo ARCH_MANAGED_LOCKED
        break
    fi
    sleep 0.2
done
[[ $(user busctl --user call org.freedesktop.ScreenSaver /org/freedesktop/ScreenSaver org.freedesktop.ScreenSaver GetActive) == 'b true' ]]
for ((i=0; i<60; ++i)); do
    logs=$(journalctl --no-pager -o cat _SYSTEMD_USER_UNIT=plasma-kwin_wayland.service)
    grep -Fxq 'Guest first locked presentation: "Virtual-0" match=true desktopFocus=false' <<<"$logs" \
        && grep -Fxq 'Guest first locked presentation: "Virtual-1" match=true desktopFocus=false' <<<"$logs" \
        && grep -Fxq 'Guest greeter above layer: 1' <<<"$logs" \
        && grep -Fxq 'Guest key sent: locker=1 state=0' <<<"$logs" && break
    sleep 0.2
done
grep -E 'Guest first locked presentation|Guest greeter above layer|Guest sample diagnostics|Guest wallpaper invalidated|Guest identity|Guest owner change|Guest unit notification|Managed wallpaper' <<<"$logs" | tail -35
grep -Fx 'Guest first locked presentation: "Virtual-0" match=true desktopFocus=false' <<<"$logs"
grep -Fx 'Guest first locked presentation: "Virtual-1" match=true desktopFocus=false' <<<"$logs"
grep -Fx 'Guest greeter above layer: 1' <<<"$logs"
for state in 0 1; do
    grep -Fx "Guest key sent: locker=1 state=$state" <<<"$logs"
done
if grep -Fq 'Guest key sent: locker=0' <<<"$logs"; then
    echo 'Locked F8 event sent to a non-greeter client' >&2
    exit 1
fi
if [[ -f /opt/probe/test-lookup-race ]]; then
    echo ARCH_PENDING_LOOKUP_DISCARDED_SUCCESSOR_LOCKED
    exit 0
fi
user systemctl --user restart plasma-plasmashell.service
locked=$(user systemctl --user show -p MainPID --value plasma-plasmashell.service)
[[ $locked != "$new" && $locked != 0 ]]
user env "$display" /opt/probe/resolver --resolve
sleep 4
logs=$(journalctl --no-pager -o cat _SYSTEMD_USER_UNIT=plasma-kwin_wayland.service)
grep -Fx "Managed wallpaper producer retired: $new" <<<"$logs"
if grep -Fq "Managed wallpaper cached: $locked " <<<"$logs"; then
    echo 'Cache accepted from restarted shell while locked' >&2
    exit 1
fi
[[ $(user busctl --user call org.freedesktop.ScreenSaver /org/freedesktop/ScreenSaver org.freedesktop.ScreenSaver GetActive) == 'b true' ]]
echo ARCH_MANAGED_RESTARTED_STILL_LOCKED
