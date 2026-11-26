# Install for one Plasma Wayland account

This enables the wallpaper handoff on lock, not on the login screen. It
leaves system packages untouched and takes effect at the next login.
Tested on CachyOS with Plasma 6.8.3 and Qt 6.12.0. This is a local source
build, not a package that can be carried across Plasma upgrades.

## Prepare the build

Build KWin (including `kwin_wayland_wrapper`), Plasma Workspace and
KScreenLocker from matching 6.8.3 sources. Use the managed patch stack and
stage the image wallpaper QML as described in
[DEVELOPMENT.md](DEVELOPMENT.md#real-plasma-publisher-headless).
Install KScreenLocker into its private `locker-prefix` per that guide.
Skip the optional guest-trace patch for a fresh install. Keep the build
and locker prefix in place: the build binaries can contain absolute
library search paths, and the locker has a compiled-in greeter fallback.

## Enable it

Run this in Bash from your normal Wayland session. Adjust `build` for
your build location and the Plasma build directory name if different.
If you already override either user service, inspect and merge that
configuration instead of running this block.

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

Save your work, then log out and back into **Plasma (Wayland)**. Do not
restart KWin in the running session. Run the following to confirm both
units are running binaries from the per-user prefix:

```bash
for unit in plasma-kwin_wayland.service plasma-plasmashell.service; do
    pid=$(systemctl --user show "$unit" -p MainPID --value)
    readlink "/proc/$pid/exe"
done
```

A few seconds after login, both processes should log a grant. A
`revoked` line with no later `granted` means locking falls back to black:

```bash
journalctl --user -b -u plasma-kwin_wayland -u plasma-plasmashell -o short-monotonic \
    | grep -E 'Lock wallpaper identity|systemd Subscribe failed|Cannot watch systemd'
```

Lock once with **Meta+L**. For a supported static image or solid color,
look for the wallpaper staying visible as desktop windows disappear and
check that the prompt appears on the first click. If no valid wallpaper
was cached, black is expected. An opaque greeter theme can conceal the
underlay.

## Roll back or upgrade Plasma

If the desktop fails to start, switch to a text console with
**Ctrl+Alt+F3** and sign in. Remove just these two overrides:

```bash
units="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
rm -f "$units/plasma-kwin_wayland.service.d/90-lock-wallpaper.conf" \
      "$units/plasma-plasmashell.service.d/90-lock-wallpaper.conf"
systemctl --user daemon-reload
```

End the failed graphical session if it is still running, then log into
Plasma again. The next login uses the stock packages. Roll back before
upgrading Plasma or Qt; re-enable only after rebuilding for the new
versions. Once the stock session is running, the private install
directory can be removed.
