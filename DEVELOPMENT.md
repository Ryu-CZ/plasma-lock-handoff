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
`v6.8.3` (`3e528155`), then apply the
[KWin private transport patch](patches/kwin-6.8.3-private-lock-wallpaper.patch).
Build both from source and test them in isolation. For the tested
per-user opt-in on a matching Plasma Wayland installation, see
[INSTALL.md](INSTALL.md).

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

## Greeter underlay and presentation test

Apply [the KScreenLocker patch](patches/kscreenlocker-6.8.3-wallpaper-underlay.patch)
to tag `v6.8.3`. Build and install into an isolated prefix, then point the test
at the patched library and enable the Wayland greeter's transparent clear
color:

```sh
cmake -S kscreenlocker -B locker-build -G Ninja -DCMAKE_INSTALL_PREFIX="$PWD/locker-prefix"
cmake --build locker-build
cmake --install locker-build
LD_LIBRARY_PATH="$PWD/locker-prefix/lib" \
KSCREENLOCKER_EXPERIMENTAL_WALLPAPER_UNDERLAY=1 \
LOCK_TEST_WALLPAPER_IMAGE=/usr/share/wallpapers/Next/contents/images/5120x2880.png \
bash prototype/test-integration.sh "$PWD/kwin-build/bin" "$PWD/workspace-build/bin/plasmashell"
```

KWin's existing locked-scene filter still hides desktop windows. The
greeter maps normally with an alpha buffer: uncovered pixels show KWin's
wallpaper or its existing black fallback, not the desktop. The prompt does
not wait for a wallpaper loading signal. A theme that paints opaque black
or an output without a cached wallpaper can still show black.

The framebuffer test samples one background pixel on each virtual output at
each lock-time presentation event through the greeter transition. It requires
wallpaper on the cached output and black on the uncached output until the
greeter supplies its own wallpaper. Using Breeze and KDE's Next image, it
caught a black sample on the cached output with both the stock greeter and
the earlier 400 ms loading gate. With the transparent greeter, three image
runs and three color runs passed, including keyboard and stacking checks.
These samples are not full-frame or physical-output validation.

With the greeter held back, the same runner adds and removes a third
virtual output, then resizes the cached output. A newly added output
without a cache is black; unaffected wallpaper survives add and remove.
The first frame rendered at the new size is black instead of stale
wallpaper. Both the solid-color and Breeze/Next runs passed. KWin evicts
removed outputs and caches whose backend output, geometry, pixel size,
scale or transform changed. This does not validate physical hotplug.

For a windowed smoke test, run the same command from a Wayland session with
`LOCK_TEST_NESTED=1`. After the virtual tests, it opens two nested windows,
waits for both wallpaper caches, then locks **only** the nested session on
the private D-Bus. The windows close automatically after four seconds of
lock time. Do not enter credentials: the test checks locker state, not
authentication. This passed with Next; it does not capture or judge the
nested frames or verify prompt responsiveness.

For the on-display checklist and safe invocation, see
[VISUAL-CHECK.md](VISUAL-CHECK.md). The user saw no black flash in either
nested window and the empty prompt appeared on the first click. This was
an isolated Breeze run, not a test of the user's usual lock theme.

### Full-frame virtual capture

To capture the isolated transition, set `KWIN_LOCK_TEST_CAPTURE_DIR` to an
existing empty directory when running the integration script with the
underlay and image enabled. The virtual test saves PNGs for each output:
frame 000 is the unlocked reference; subsequent frames are lock-time
presentations through the first 500 ms after both outputs show the greeter
wallpaper. The images are saved after sampling to avoid encoding during
the transition. These are ordered per output, not a timed video.

With Breeze and Next, 95 locked frames were captured across both outputs.
No frame was fully black on the cached output; seven initial locked
frames were fully black on the uncached output, as expected. The blue
test window was visible only in the unlocked reference. A contact sheet
showed the clock appear over the cached background before the Next image
arrived. GPU readback can perturb virtual frame timing.

The capture also saves before/after snapshots of an isolated pointer click.
With Breeze/Next the clock-only screen responded by revealing the empty
password field within the 450 ms observation window, and the session
remained locked. There was no password entry or authentication attempt.
The capture can contain the greeter's account name and avatar; keep the
raw images private. No host display was captured.

### Private Wayland transport fixture

The same runner exercises `testPrivateWallpaperProducer` on the virtual
backend before the legacy D-Bus smoke test. The server grants the fixture
its own socketpair; public clients cannot discover or bind the protocol.
Two distinct SHM colors replace the blue test window on lock. Invalid size,
format and truncated storage are rejected; writing to released SHM does
not change cached pixels. The test checks the first newly rendered locked presentation on both
outputs after draining in-flight unlocked frames. It revokes revision A
while unlocked, rejects a late A frame, presents revision B on the next
lock, and revokes B while still locked. It also checks resize, same-name
hotplug, and black fallback on disconnect while the session stays locked. The existing keyboard and
stacking tests pass in the same runs.

Final solid-color and Breeze/Next runs each reported 7 passed, 0 failed.
Both KWin patches were reapplied to a clean 6.8.3 index and matched the
built source. Only the test fixture opens the private connection today;
Plasma still uses the experimental D-Bus path in the smoke test. No
visible session or host capture was used for this milestone.

### Real Plasma publisher (headless)

Apply [Plasma's private publisher patch](patches/plasma-workspace-6.8.3-private-lock-wallpaper.patch)
after the two earlier Plasma patches, and apply
[KWin's Plasma integration test patch](patches/kwin-6.8.3-plasma-lock-wallpaper-test.patch)
after the two earlier KWin patches. For the existing-connection scenario,
also apply the [Plasma](patches/plasma-workspace-6.8.3-desktop-wallpaper-grant-test.patch)
and [KWin](patches/kwin-6.8.3-desktop-wallpaper-grant-test.patch) desktop
grant test patches, then apply the [Plasma](patches/plasma-workspace-6.8.3-managed-wallpaper-grant.patch)
and [KWin](patches/kwin-6.8.3-managed-wallpaper-grant.patch) managed-grant
patches last. Build as above. Stage the patched image
wallpaper QML before running either variant: Plasma's default desktop
may use the image plugin even when the test greeter uses a solid color.
With the private KScreenLocker prefix, run:

```sh
LD_LIBRARY_PATH="$PWD/locker-prefix/lib" \
KSCREENLOCKER_EXPERIMENTAL_WALLPAPER_UNDERLAY=1 \
LOCK_TEST_PRIVATE=1 \
bash prototype/test-integration.sh "$PWD/kwin-build/bin" "$PWD/workspace-build/bin/plasmashell"
```

Stage the patched wallpaper QML in a local data directory (adjust the
source path to your patched Plasma Workspace checkout). For the image
variant, also set `LOCK_TEST_WALLPAPER_IMAGE` as above:

```sh
data="$PWD/wallpaper-data"
package="$data/plasma/wallpapers/org.kde.image"
mkdir -p "$package"
cp -a /usr/share/plasma/wallpapers/org.kde.image/. "$package/"
cp plasma-workspace/wallpapers/image/imagepackage/contents/ui/{main,ImageStackView}.qml "$package/contents/ui/"
export XDG_DATA_DIRS="$data:${XDG_DATA_DIRS:-/usr/share}"
```

The image test uses two generated images in Plasma for exact pixel
assertions; the greeter uses the provided image. An unpatched image
plugin does not announce readiness, so private image publishing fails
closed. The test launches only the selected
shell with a private inherited socket, keeps its ordinary desktop
connection separate, and disables both ends of the legacy pixel transport.
D-Bus is still used to configure test wallpapers on the private bus.
The test holds the greeter back for the first newly rendered locked frame
checks and does not save frame images. With the private publisher still
connected, it also sends a non-text function key before and after the
greeter maps: the desktop loses keyboard focus and receives neither key
event during lock. The mapped greeter is in the above layer and stacks
above the test desktop window.

All seven real-shell scenarios passed with both solid-color and image
wallpapers and the patched QML staged. The late-grant test waits until both configured
wallpapers are visible and verifies there is no private cache. It then
passes the producer FD over an inherited test-only socket without changing
either view or wallpaper. Both outputs publish and retain their expected
wallpaper on the first newly rendered locked frame. This exercises
attachment, not authentication or managed regrant.

`desktop-grant` delivers no producer FD. The test selects the shell's
normal Wayland connection after both wallpapers render. Plasma binds
using Qt's display, republishes after withdrawal and rebind without
desktop changes, and shows both expected wallpapers on the first locked
frame. A retired resource on another normal connection cannot revoke
or overwrite the new cache. This selector is test-only and reconnect
is disabled for its borrowed display; it is not managed authentication.

The mixed-scale regression reproduced the missing 150% cache before the
fix. Qt Quick already multiplies the logical grab target by the window's
device pixel ratio; passing a scaled target applied it twice. With a
logical target, the 100% and 150% outputs both receive correctly sized
frames and show the right wallpaper on the first newly rendered locked
presentation. Desktop keyboard isolation and greeter stacking also pass.
Handoff, mixed-scale handoff, late grant, desktop grant,
unsupported-plugin revocation, publisher disconnect, and unmanaged denial each run in their own headless compositor with a fresh home, configuration,
runtime directory and private bus. Each exits while locked, without
requesting unlock or entering credentials. The disconnect scenario also
checks replacement and republishing after resize. The existing fixture
and legacy D-Bus smoke tests remain a separate runner mode. In
`managed-denied`, both binaries opt in, but the disposable non-systemd
bus qualifies for no grant: lock stays black on both outputs until
the greeter maps. This launcher cannot establish managed success. Use the
[display-manager guest modes](STARTUP.md#current-acceptance-matrix) for
the normal Plasma startup path. Those runs use a virtual backend; the
ungated run disables wallpaper publishing and checks input and stacking,
not first-frame pixels or latency.

Production still needs a stable binding
between the shell's screen and the compositor output across replug, and a
way to retry a publication that was ignored during lock. The image
plugin's readiness no longer revokes when only window exposure changes
(`testimagefrontend` in the Plasma build covers this), so ordinary early
locks keep their frame; a real wallpaper change during lock still shows
black until unlock.

### Production decision

Do not promote the RGB D-Bus prototype to a production interface.
[TRANSPORT.md](TRANSPORT.md) maps the relevant existing APIs and describes
the private endpoint verified with both the bounded SHM fixture and a
real Plasma publisher. The existing-connection managed path has passed
a disposable display-manager login; live deployment and GPU sharing
remain follow-ups.

Keep unlock separate. Retaining a greeter image would need its own review
of what is retained and when desktop input is restored. No unlock change
is needed to validate the current lock design.

See [the plan](PLAN.md) for the physical validation still deferred.
