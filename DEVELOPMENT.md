# Build and test

Sources: Plasma 6.8.3. Built on CachyOS with Qt 6.12.0 and 6.12.1. Build all
three components against the same Qt. Test in isolation; to run it in a real
session see [INSTALL.md](INSTALL.md).

## Patch stack

Apply in this order, to tag `v6.8.3`.

| Component | # | Patch (`patches/`) | Adds |
| --- | --- | --- | --- |
| kscreenlocker | 1 | `kscreenlocker-6.8.3-wallpaper-underlay` | Transparent greeter |
| plasma-workspace (`4302f699`) | 1 | `plasma-workspace-6.8.3-wallpaper-readback` | Wallpaper-only grab and test |
| | 2 | `plasma-workspace-6.8.3-publish-lock-wallpaper` | D-Bus publisher (test transport) |
| | 3 | `plasma-workspace-6.8.3-private-lock-wallpaper` | Private SHM publisher, image readiness |
| | 4 | `plasma-workspace-6.8.3-desktop-wallpaper-grant-test` | Existing-connection test hook |
| | 5 | `plasma-workspace-6.8.3-managed-wallpaper-grant` | Managed grant |
| | 6 | `plasma-workspace-6.8.3-lock-wallpaper-retry` | Retry a grab skipped before the window is exposed |
| kwin (`3e528155`) | 1 | `kwin-6.8.3-lock-wallpaper` | Cache, underlay, D-Bus receiver, tests |
| | 2 | `kwin-6.8.3-private-lock-wallpaper` | Private protocol |
| | 3 | `kwin-6.8.3-plasma-lock-wallpaper-test` | Real-shell tests |
| | 4 | `kwin-6.8.3-desktop-wallpaper-grant-test` | Existing-connection tests |
| | 5 | `kwin-6.8.3-managed-wallpaper-grant` | Managed grant |
| | opt | `kwin-6.8.3-managed-wallpaper-guest-trace` | VM guest hooks only; apply last, not for installs |

## Build

Needs PlasmaWaylandProtocols 1.23.0 or later. If it is not installed system-wide,
add a local prefix with `CMAKE_PREFIX_PATH`. Run in a build directory that holds
the three source checkouts.

```sh
repo=/path/to/plasma-lock-handoff
git -C kscreenlocker apply "$repo/patches/kscreenlocker-6.8.3-wallpaper-underlay.patch"
for p in wallpaper-readback publish-lock-wallpaper private-lock-wallpaper \
         desktop-wallpaper-grant-test managed-wallpaper-grant lock-wallpaper-retry; do
    git -C plasma-workspace apply "$repo/patches/plasma-workspace-6.8.3-$p.patch"
done
for p in lock-wallpaper private-lock-wallpaper plasma-lock-wallpaper-test \
         desktop-wallpaper-grant-test managed-wallpaper-grant; do
    git -C kwin apply "$repo/patches/kwin-6.8.3-$p.patch"
done

cmake -S kscreenlocker -B locker-build -G Ninja -DCMAKE_INSTALL_PREFIX="$PWD/locker-prefix"
cmake --build locker-build
cmake --install locker-build

cmake -S plasma-workspace -B plasma-workspace-build -G Ninja -DBUILD_TESTING=ON
cmake --build plasma-workspace-build --target plasmashell kworkspace shelltest testimagefrontend

cmake -S kwin -B kwin-build -G Ninja -DBUILD_TESTING=ON
cmake --build kwin-build --target kwin_wayland kwin_wayland_wrapper testLockScreen
```

## Stage the wallpaper QML

Plasma's default desktop may use the image plugin even when the test greeter uses
a solid color. An unpatched plugin announces no readiness, so image publishing
fails closed.

```sh
data="$PWD/wallpaper-data"
package="$data/plasma/wallpapers/org.kde.image"
mkdir -p "$package"
cp -a /usr/share/plasma/wallpapers/org.kde.image/. "$package/"
cp plasma-workspace/wallpapers/image/imagepackage/contents/ui/{main,ImageStackView}.qml "$package/contents/ui/"
export XDG_DATA_DIRS="$data:${XDG_DATA_DIRS:-/usr/share}"
```

## Wallpaper readback test

`DesktopView::grabWallpaperFrame()` renders the wallpaper item's subtree to an
image. It reads no wallpaper file, captures no composed desktop, writes no file
and exposes no D-Bus API. It is an asynchronous CPU grab, not a GPU texture. So
the frame must be captured **before** a lock; locking never waits for it.

The test needs the Plasma Nano shell and the color and image wallpaper plugins.
For a local Nano prefix, add its `share` to `XDG_DATA_DIRS` (keep `/usr/share`)
and its QML root to `QML_IMPORT_PATH`. `shelltest` starts its own mock
compositor.

```sh
(
    set -eu
    tmp=$(mktemp -d)
    trap 'rm -rf -- "$tmp"' EXIT
    unset DISPLAY WAYLAND_DISPLAY WAYLAND_SOCKET SESSION_MANAGER
    export HOME="$tmp" XDG_CONFIG_HOME="$tmp/config" XDG_CACHE_HOME="$tmp/cache"
    export XDG_DATA_HOME="$tmp/data" XDG_STATE_HOME="$tmp/state"
    export QT_NO_XDG_DESKTOP_PORTAL=1 QT_QUICK_BACKEND=software
    dbus-run-session -- "$PWD/plasma-workspace-build/bin/shelltest" testWallpaperFrame testScreenInsertion
)
```

It loads two desktop views with a color and a two-tone image. A red item covers
each wallpaper: it must show in the composed desktop and not in the grab. The
test also checks image placement and frame size.

`testimagefrontend` (expected: 9 passed) includes
`testLockWallpaperReadyWhileUnexposed`: hiding the view must not revoke
readiness.

## Integration script

`prototype/test-integration.sh <KWin bin dir> <plasmashell>` has two modes. Both
use virtual outputs, temporary configuration and a private session bus without
the real system bus. They need `kwriteconfig6`, `gdbus` and the installed
ActivityManager service. Nothing is installed, the host is not locked.

| Variable | Effect |
| --- | --- |
| `LD_LIBRARY_PATH=$PWD/locker-prefix/lib` | Use the patched locker |
| `KSCREENLOCKER_EXPERIMENTAL_WALLPAPER_UNDERLAY=1` | Transparent greeter |
| `LOCK_TEST_WALLPAPER_IMAGE=<file>` | Image variant; default is solid color. Tested with `/usr/share/wallpapers/Next/contents/images/5120x2880.png` |
| `LOCK_TEST_PRIVATE=1` | Real-shell scenarios (second mode) |
| `LOCK_TEST_NESTED=1` | Also lock a nested two-window session; first mode only |
| `LOCK_TEST_SHELL_PACKAGE=<dir>` | Use a custom lock screen; first mode only ([VISUAL-CHECK.md](VISUAL-CHECK.md)) |
| `KWIN_LOCK_TEST_CAPTURE_DIR=<empty dir>` | Save frames, see below |

### Protocol fixtures and D-Bus smoke test

```sh
LD_LIBRARY_PATH="$PWD/locker-prefix/lib" \
KSCREENLOCKER_EXPERIMENTAL_WALLPAPER_UNDERLAY=1 \
bash prototype/test-integration.sh "$PWD/kwin-build/bin" "$PWD/plasma-workspace-build/bin/plasmashell"
```

Expected: 7 passed. The tests:

- `testWallpaperHandoff`
- `testWallpaperInvalidatedOnResize`
- `testPrivateWallpaperProducer` ([coverage](TRANSPORT.md#tests))
- `testKeyboard`
- `testStackingOrder`

The script then starts both patched binaries. It checks that Plasma publishes
both outputs over D-Bus and that KWin ignores another bus owner.

- `testWallpaperHandoff` samples one background pixel per output at each
  lock-time presentation until the greeter draws its wallpaper. The cached output
  must show wallpaper, the uncached one black. These are samples, not full frames
  or physical outputs.
- With the greeter held back, the tests add and remove a third output and resize
  the cached one. Uncached and resized outputs are black; others keep wallpaper.

The D-Bus transport is for tests only. Plasma enables it with
`PLASMA_EXPERIMENTAL_LOCK_WALLPAPER=1`; KWin with
`KWIN_EXPERIMENTAL_LOCK_WALLPAPER_SHELL=<approved shell executable>` and checks
bus owner, Wayland client, executable and output size before copying a frame.
It lets no desktop window or input through the lock filter.

### Real Plasma publisher (headless)

Stage the QML first.

```sh
LD_LIBRARY_PATH="$PWD/locker-prefix/lib" \
KSCREENLOCKER_EXPERIMENTAL_WALLPAPER_UNDERLAY=1 \
LOCK_TEST_PRIVATE=1 \
bash prototype/test-integration.sh "$PWD/kwin-build/bin" "$PWD/plasma-workspace-build/bin/plasmashell"
```

Run it with and without `LOCK_TEST_WALLPAPER_IMAGE`. All seven scenarios must
pass in both. Each has its own compositor, home, configuration, runtime directory
and bus, and exits while locked without unlocking or entering credentials.

| Scenario | Checks |
| --- | --- |
| `handoff` | Both outputs show their wallpaper on the first new locked frame; desktop loses keyboard focus and receives no function key before or after the greeter maps; greeter in the above layer |
| `mixed-scale` | The same at 100% and 150% |
| `late-grant` | Grant after both wallpapers are drawn: no cache before, then publish without any desktop change. Descriptor passed over a test socket; no authentication |
| `desktop-grant` | Grant on the shell's normal connection, no descriptor: publish, withdraw, rebind, republish; a retired resource on another connection cannot change the cache. Selected by PID, reconnect disabled; not managed authentication |
| `revoke` | Switching to an unsupported wallpaper plugin clears the cache |
| `disconnect` | Publisher disconnect; replacement and republish after a resize |
| `managed-denied` | Both binaries opted in on a non-systemd bus: no grant, black until the greeter maps. Managed success needs a [VM guest](STARTUP.md#matched-runtime-managed-guest) |

The image variant uses two generated images in Plasma for exact pixel checks; the
greeter uses the given image. Only the selected shell gets the private socket;
both ends of the D-Bus pixel transport are off. D-Bus only sets the test
wallpapers. The greeter is held back for the first-frame checks. No frame images
are saved.

### Nested windows

Add `LOCK_TEST_NESTED=1` to the first command, from a Wayland session. After the
virtual tests it opens two windows, waits for both caches, locks **only** the
nested session and closes after 4 s. Do not enter credentials. It checks locker
state, not what the frames look like: for that, see
[VISUAL-CHECK.md](VISUAL-CHECK.md).

### Full-frame capture

With the underlay and image enabled, set `KWIN_LOCK_TEST_CAPTURE_DIR`.

- Per output, frame 000 is the unlocked reference.
- The rest are lock-time presentations, until 500 ms after both outputs show the
  greeter wallpaper.
- Frames are ordered per output, not timed. GPU readback can disturb timing.
- Snapshots around one pointer click show whether the password field appears.

The captures can contain the account name and avatar. Keep them private.

## Limits of these tests

- Virtual outputs only. No physical timing, physical hotplug or multi-GPU.
- An opaque black theme, or an output without a cached wallpaper, still shows
  black.
- Only static image and color wallpapers are supported.

Open items are in [PLAN.md](PLAN.md).
