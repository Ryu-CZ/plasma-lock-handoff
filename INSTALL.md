# Manual install for one account

Installs the lock handoff (not the login handoff) from your own build into
`~/.local/opt`, for one Plasma Wayland account. System packages stay untouched.
Takes effect at the next login.

**The live PC now uses the
[maintenance guard](../plasma-handoff-maintenance/INSTALL.md) instead.** Use one
way, not both. The block below refuses to run if either unit has a drop-in.

Tested on CachyOS, Plasma 6.8.3, Qt 6.12.0, and after a rebuild with Qt 6.12.1.
It is a local source build and does not survive a Plasma or Qt upgrade.

## 1. Build

1. Build KScreenLocker, Plasma Workspace and KWin (including
   `kwin_wayland_wrapper`) as in [DEVELOPMENT.md](DEVELOPMENT.md#build). Leave
   out the guest-trace patch.
2. [Stage the wallpaper QML](DEVELOPMENT.md#stage-the-wallpaper-qml) in the build
   directory.
3. Keep the build directory and `locker-prefix`: the binaries can contain
   absolute library paths, and the locker has a compiled-in greeter fallback.

Undo: nothing outside the build directory has changed.

## 2. Enable

Run in Bash from your Wayland session. Set `build` to your build directory. If
you already override either unit, merge by hand instead.

It creates `~/.local/opt/plasma-lock-handoff-6.8.3` and one
`90-lock-wallpaper.conf` drop-in for each of `plasma-kwin_wayland.service` and
`plasma-plasmashell.service`.

```bash
(
set -eu
build="$HOME/.cache/plasma-handoff-6.8.3"
prefix="$HOME/.local/opt/plasma-lock-handoff-6.8.3"
units="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
kwin="$units/plasma-kwin_wayland.service.d/90-lock-wallpaper.conf"
shell="$units/plasma-plasmashell.service.d/90-lock-wallpaper.conf"

for unit in plasma-kwin_wayland.service plasma-plasmashell.service; do
    if [[ -n $(systemctl --user show "$unit" -p DropInPaths --value) ]]; then
        echo "Existing drop-ins for $unit; inspect them first." >&2
        exit 1
    fi
done
[[ ! -e $prefix && ! -e $kwin && ! -e $shell ]]
mkdir -p "$prefix"/{bin,lib,share} "${kwin%/*}" "${shell%/*}"

install -m755 "$build/kwin-build/bin/"{kwin_wayland,kwin_wayland_wrapper} \
    "$build/plasma-workspace-build/bin/plasmashell" "$prefix/bin/"
install -m755 "$build/kwin-build/bin/libkwin.so.6" \
    "$build/plasma-workspace-build/bin/libkworkspace6.so.6" \
    "$build/locker-prefix/lib/libKScreenLocker.so.6" "$prefix/lib/"
cp -a "$build/locker-prefix/lib/libexec" "$prefix/lib/"
cp -a "$build/wallpaper-data/plasma" "$prefix/share/"

svcpath=$(systemctl --user show-environment | awk '/^PATH=/{sub(/^PATH=/,"");print}')
data=$(systemctl --user show-environment | awk '/^XDG_DATA_DIRS=/{sub(/^XDG_DATA_DIRS=/,"");print}')
cat >"$kwin" <<EOF
[Service]
ExecStart=
ExecStart=$prefix/bin/kwin_wayland_wrapper --xwayland
Environment="PATH=$prefix/bin:${svcpath:-/usr/bin}" "LD_LIBRARY_PATH=$prefix/lib"
Environment=KWIN_EXPERIMENTAL_MANAGED_LOCK_WALLPAPER=1 KSCREENLOCKER_EXPERIMENTAL_WALLPAPER_UNDERLAY=1
UnsetEnvironment=KWIN_TEST_MANAGED_WALLPAPER_TRACE KWIN_TEST_MANAGED_WALLPAPER_FIRST_FRAME KWIN_TEST_MANAGED_WALLPAPER_UNGATED KWIN_TEST_MANAGED_LOOKUP_RACE KWIN_TEST_MANAGED_LOCKED_REVOCATION
EOF
cat >"$shell" <<EOF
[Service]
ExecStart=
ExecStart=$prefix/bin/plasmashell --no-respawn
Environment="LD_LIBRARY_PATH=$prefix/lib" "XDG_DATA_DIRS=$prefix/share:${data:-/usr/local/share:/usr/share}"
Environment=PLASMA_EXPERIMENTAL_MANAGED_LOCK_WALLPAPER=1
EOF
systemctl --user daemon-reload
)
```

`UnsetEnvironment` names five of the guest-trace test variables, not
`KWIN_TEST_MANAGED_SUBSCRIBE_RACE` or `KWIN_TEST_MANAGED_PUBLISH_FAIL_ONCE`.
They do nothing without that patch.

Undo: [step 5](#5-roll-back).

## 3. Log in again

Save your work, log out, log in to **Plasma (Wayland)**. Do not restart KWin in
the running session.

## 4. Check

Both units must run from the new prefix:

```bash
for unit in plasma-kwin_wayland.service plasma-plasmashell.service; do
    pid=$(systemctl --user show "$unit" -p MainPID --value)
    readlink "/proc/$pid/exe"
done
```

Both processes should log a grant within a few seconds. `revoked` with no later
`granted` means locks are black
([line meanings](README.md#check-a-live-system)).

```bash
journalctl --user -b -u plasma-kwin_wayland -u plasma-plasmashell -o short-monotonic \
    | grep -E 'Lock wallpaper identity|systemd Subscribe failed|Cannot watch systemd'
```

Lock once with **Meta+L**. With a static image or solid color the wallpaper stays
while windows disappear, and the prompt appears on the first click. Black is
expected without a cached wallpaper. An opaque greeter theme hides the underlay.

## 5. Roll back

If the desktop does not start, switch to a text console (**Ctrl+Alt+F3**) and
sign in. Remove the two drop-ins:

```bash
units="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
rm -f "$units/plasma-kwin_wayland.service.d/90-lock-wallpaper.conf" \
      "$units/plasma-plasmashell.service.d/90-lock-wallpaper.conf"
systemctl --user daemon-reload
```

End the failed graphical session if it still runs, then log in. The next login
uses the stock packages, and the install directory can then be removed.

## Upgrading Plasma or Qt

Roll back **before** the upgrade. Enable again only after rebuilding against the
new versions.
