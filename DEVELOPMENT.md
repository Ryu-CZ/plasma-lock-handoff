# Plasma 6.8.3 wallpaper readback

The [Plasma Workspace patch](patches/plasma-workspace-6.8.3-wallpaper-readback.patch)
adds an internal `DesktopView::grabWallpaperFrame()` helper and a shell autotest.
It starts from the wallpaper item already in the desktop scene, not a wallpaper
filename or a capture of the composed desktop. It does not expose a D-Bus API,
write a wallpaper file, or change how Plasma locks.

This uses Qt Quick's asynchronous item grab to prove that the pixels can be
isolated. It renders the item's subtree to an image; it does **not** hand KWin
the hot GPU texture or promise zero-copy. A production path needs to retain
wallpaper-only content **before** lock, never wait for a readback on lock.

## Reproduce

Apply the patch to Plasma Workspace tag `v6.8.3` (`4302f699`). Build on a
matching Plasma development environment, with PlasmaWaylandProtocols 1.23.0
or later. The shell test needs the matching Plasma Nano shell and the standard
color and image wallpaper plugins.

```sh
git -C plasma-workspace apply /path/to/wallpaper-readback.patch
cmake -S plasma-workspace -B workspace-build -G Ninja -DBUILD_TESTING=ON
cmake --build workspace-build --target plasmashell shelltest
```

Use the full patch filename from the link above. To run the targeted test with
an isolated home and private session bus (the shell test starts its own mock
Wayland compositor):

```sh
(
    set -eu
    tmp=$(mktemp -d)
    trap 'rm -rf -- "$tmp"' EXIT
    unset DISPLAY WAYLAND_DISPLAY WAYLAND_SOCKET SESSION_MANAGER
    export HOME="$tmp" XDG_CONFIG_HOME="$tmp/config" XDG_CACHE_HOME="$tmp/cache"
    export XDG_DATA_HOME="$tmp/data" XDG_STATE_HOME="$tmp/state"
    export QT_NO_XDG_DESKTOP_PORTAL=1 QT_QUICK_BACKEND=software
    dbus-run-session -- "$PWD/workspace-build/bin/shelltest" testWallpaperFrame testScreenInsertion
)
```

If Nano is built into a local prefix, add its `share` directory to
`XDG_DATA_DIRS` (keeping `/usr/share` for system packages) and its QML module
root to `QML_IMPORT_PATH` first. Configure CMake with `CMAKE_PREFIX_PATH`
pointing at a local dependency prefix if the protocols aren't installed system-wide.

## Results and next boundary

Both targets built on CachyOS with Qt 6.12. Both selected tests passed. The new
test loads two desktop views, a color wallpaper and a two-tone image wallpaper.
It checks that a red scene item covers each wallpaper in the composed desktop
but is absent from the wallpaper readback; it also checks image placement and
frame dimensions. No distro packages or live-session settings were changed.

Next: establish a dedicated Plasma-to-KWin handoff for already-rendered,
wallpaper-only buffers. Prototype with static wallpapers first. Test that the
compositor retains only a valid buffer for the matching output, rejects a
stale or incompatible buffer, and never lifts its locked visibility or input
filter. Test the actual order of presented frames with the greeter delayed.
This patch does not implement any of those compositor behaviors.
