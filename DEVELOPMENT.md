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

## Plasma-side results

Both targets built on CachyOS with Qt 6.12. Both selected tests passed. The new
test loads two desktop views, a color wallpaper and a two-tone image wallpaper.
It checks that a red scene item covers each wallpaper in the composed desktop
but is absent from the wallpaper readback; it also checks image placement and
frame dimensions. No distro packages or live-session settings were changed.

## Experimental KWin integration

On top of the readback patch, apply
[Plasma wallpaper publisher](patches/plasma-workspace-6.8.3-publish-lock-wallpaper.patch).
Apply the [KWin patch](patches/kwin-6.8.3-lock-wallpaper.patch) to KWin tag
`v6.8.3` (`3e528155`). Build both from source; do not install either into your
running session.

```sh
cmake --build workspace-build --target plasmashell
cmake -S kwin -B kwin-build -G Ninja -DBUILD_TESTING=ON
cmake --build kwin-build --target kwin_wayland testLockScreen
bash prototype/test-integration.sh "$PWD/kwin-build/bin" "$PWD/workspace-build/bin/plasmashell"
```

The script runs KWin's virtual framebuffer tests, then starts both patched
binaries on a private session bus with temporary configuration and no access
to the real system bus. It uses `kwriteconfig6`, `gdbus`, and the installed
ActivityManager service. It does not install packages or start a host lock.

- The framebuffer test shows a blue desktop window before lock, wallpaper
  instead of that window while the real greeter is held back, black on an
  uncached output, greeter pixels after release, and the desktop after unlock.
  The upstream keyboard and lock stacking tests passed too.
- Patched Plasma published frames for both virtual outputs. KWin rejected a
  request to clear the cache from a different D-Bus owner.
- The prototype is opt-in: Plasma checks `PLASMA_EXPERIMENTAL_LOCK_WALLPAPER=1`;
  KWin requires `KWIN_EXPERIMENTAL_LOCK_WALLPAPER_SHELL` to name the approved
  shell executable. It checks the bus owner, Wayland client, executable and
  output dimensions before copying a frame. It does not allow normal desktop
  windows or input through the lock filter.
- Static image and color wallpapers are the initial scope. This uses a
  bounded copy, not zero-copy GPU sharing. The greeter covers the cached image
  through normal composition; if the greeter itself supplies an opaque black
  startup frame, it can still be visible. No guarantee is made about every
  presented frame or live multi-GPU displays. Unlock still uses stock KWin
  behavior.

## Experimental greeter readiness

Apply [the KScreenLocker patch](patches/kscreenlocker-6.8.3-wait-for-wallpaper.patch)
to tag `v6.8.3`. Set `KSCREENLOCKER_EXPERIMENTAL_WAIT_FOR_WALLPAPER=1` in
the **isolated compositor's environment** so its greeter inherits it.

Each Wayland greeter view with a wallpaper that advertises `loading=true`
waits before mapping. It maps once loading clears, or around 400 ms later if
the plugin stalls. This leaves the existing KWin fallback visible during the
wait. UI creation, lock state, input filtering, and authentication remain
unchanged. Plugins that don't report loading, and black frames after the
deadline, are not covered. This is a pre-map gate, not an explicit
compositor presentation acknowledgement.

Built and installed to a temporary prefix for tests only. With the patched
library and greeter, KWin's `testWallpaperHandoff` passed with a local wallpaper
fixture that clears loading after 100 ms and with one that never clears it.
Both virtual outputs logged the expected branch in each run. The reverse
handoff is still unimplemented.
