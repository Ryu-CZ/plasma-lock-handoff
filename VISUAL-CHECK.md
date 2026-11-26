# Lock handoff visual checks

## Main-session check

**Result: passed for the user's machine.** The patched 6.8.3 build
(`705c718` code) was enabled using the [per-user install](INSTALL.md),
leaving stock packages in place. After logout and login, the wrapper, KWin
and Plasma Shell were confirmed running from the per-user prefix.
The user tried the lock and reported it worked. This is a practical
check on that setup, not frame-by-frame measurement or a compatibility claim.

**2026-11-26: open regression report.** After Qt went from 6.12.0 to 6.12.1
(CachyOS rebuilds installed 2026-11-25 and 2026-11-26), the user saw a
very short whole-screen black or dim when locking. It is not the switch
to the separate lock image: that only darkens the left 40%. The installed
`plasmashell` had been built against 6.12.0 and uses Qt private API. The
running KWin was the combined
[login-handoff test build](../plasma-login-handoff/physical/README.md),
already built against 6.12.1.

All patched binaries were rebuilt against Qt 6.12.1 from source trees
verified against the documented patch stacks. Both private-runner
variants (solid color and Next image) passed all seven scenarios. They
were installed into both per-user prefixes with
`*.bak-20261126-pre-qt6121-rebuild` backups. **Result: passed.** After
logging in at 20:10, the running KWin and `plasmashell` matched the new
builds byte for byte. The user reported that lock and unlock looked good.
This was not a frame-by-frame measurement. Because the suspected grant
race depends on timing at login, one good session does not rule it out.

**2026-11-26: identity fixes installed, pending relogin.** The subscribe
and publish recovery fixes (see the [acceptance matrix](STARTUP.md#current-acceptance-matrix))
were installed into both prefixes with `*.bak-20261126-pre-identity-fix`
backups. After the next login, check the `Lock wallpaper identity`
journal lines described in [INSTALL.md](INSTALL.md), then lock.

**Login at 20:29:50: grant OK; dim on the first lock and unlock only.**
Both grants were logged by 20:29:53. The first greeter started at
20:29:58.28, about 0.3 s after PowerDevil reported "Started" following
a 4.5 s DDC/CI probe of the external monitor. The first unlock came at
about 20:30:03. Later locks (20:30:19, 20:30:32) looked fine. Suspects:
PowerDevil's startup brightness write over DDC/CI, or a lock before
Plasma's first wallpaper submission, which is not logged.
**Delayed-lock test: passed, no dim.** In the session that logged in at
20:34:36, both grants came by 20:34:38.5 and PowerDevil started at
20:34:43.5. The first lock was at 20:36:04 and the unlock at about
20:36:08, and the user saw no dim on either. The dim is therefore a
startup-window effect, not a first-lock effect.

**Cause found: Plasma revoked the frame during the lock.** Temporary
logging (not committed) showed that, for a lock within a few seconds
of login, the wallpaper was cached before the lock, then cleared while
still locked: at 20:44:12.11 (0.35 s after the lock), 21:03:13.18
(0.94 s) and 21:09:01.82 (2.8 s). KWin rejects submissions while locked,
so the semi-transparent greeter showed over black until unlock.
PowerDevil started after the first and last clears, which rules it out.
The trigger was the image wallpaper's `lockWallpaperReady`. Its
`TransientImage` reported `Loading` while the size, DPR, source and config
were unchanged. `TransientImage` does this whenever its window is not
exposed. The likely route is that KWin stops frame callbacks to the
covered desktop, and a plasmashell still drawing at startup is then
marked unexposed. That explains why idle sessions never showed it.

**Fix passed (Plasma readiness latch).** The patched `ImageStackView`
stays ready through `Loading` only for the same item, source, size, fill
mode, color and blur that were last ready; any real change still
revokes. A new `testLockWallpaperReadyWhileUnexposed` hides the view,
which fails on the old QML and passes with the fix (frontend 9/9). Both
private runner variants passed all seven scenarios, as did the
seven-test protocol fixture suite. With the fix live, the
21:18:51 lock again hit `Loading` 3.2 s later, readiness stayed true, and
KWin kept the cache through unlock. The user saw no dim on lock; a
possible dim on unlock was the lock image's darkened strip, not a
change in the frame. During these tests, logging back in 8 s after a
logout gave a separate black screen with no desktop: the new session
could not start while the old `graphical-session.target` was still
stopping. That belongs to the
[logout handoff](../plasma-logout-handoff/README.md), not to this
patch.

## Windowed check

**Result: passed (windowed Breeze review).** With build `f01bffe` on a
Plasma Wayland host and the Breeze/Next image, the user saw the nested
desktop UI disappear and the wallpaper stay visible with no black flash
in either window. The first click revealed an empty password field; no
credentials were entered. The terminal reported seven preflight passes,
both `WL-0` and `WL-1` wallpaper caches, and `Nested locker is active`.
This run used the legacy test-only publisher, not the private transport.

Run only when someone is at the host Wayland display
and ready to watch. This opens two nested output windows; it does not
replace or lock the host compositor, install packages, or record anything.
It checks the visible windowed path, not native DRM scanout or monitor timing.

## Run

Use the patched local builds and private KScreenLocker prefix described in
[DEVELOPMENT.md](DEVELOPMENT.md). From the project directory in a terminal
on the host Wayland session, set these paths to match your local builds:

```sh
build_root="$HOME/.cache/plasma-handoff-6.8.3"
env -u KWIN_LOCK_TEST_CAPTURE_DIR \
    LOCK_TEST_NESTED=1 \
    LD_LIBRARY_PATH="$build_root/locker-prefix/lib" \
    KSCREENLOCKER_EXPERIMENTAL_WALLPAPER_UNDERLAY=1 \
    LOCK_TEST_WALLPAPER_IMAGE=/usr/share/wallpapers/Next/contents/images/5120x2880.png \
    bash prototype/test-integration.sh "$build_root/kwin-build/bin" \
    "$build_root/plasma-workspace-build/bin/plasmashell"
```

Let the virtual tests finish. When the nested desktop appears, watch for
the switch about two seconds after both wallpaper caches are ready. The
windows close automatically after four seconds of lock time. Ctrl+C in
the launching terminal aborts. Do not type or submit credentials.

## Repeat with the local lock screen override

**Result: passed for the observed nested window.** With test setup
`5bf9130`, the user recognized their custom lock screen, saw the desktop
disappear without a black flash, and got the password prompt on the
first click. The test used the stock Next wallpaper intentionally. The
other custom-theme output and native display timing were not verified.

**Repeat at `705c718`: passed (windowed custom theme).** The user saw no
black flash or visible handoff and reported the prompt appeared on the
first click. Preflight passed 7 checks, both windowed outputs cached the
Next wallpaper, and the nested locker loaded the staged `LockScreenUi.qml`.
This still uses the legacy test publisher and does not verify native
display timing.

To stage the local Plasma shell package in the disposable data directory,
add this environment variable
to the command above (use `set build_root "$HOME/.cache/plasma-handoff-6.8.3"`
for the assignment in Fish):

```sh
LOCK_TEST_SHELL_PACKAGE="$HOME/.local/share/plasma/shells/org.kde.plasma.desktop"
```

The greeter must report `Greeter resolved the staged LockScreenUi.qml`.
A virtual smoke run confirmed resolution of that file and two wallpaper
caches. The custom run stays locked for ten seconds for the prompt
check. It still uses the test wallpaper and settings, not the live
lock-screen configuration.

## Observe

1. Check each nested window from desktop to lock. Desktop UI should
   disappear immediately, the wallpaper should remain behind the greeter,
   and there should be no intervening black flash. If the windows overlap,
   repeat and watch the other one; do not mark an obscured output as passed.
2. Click a blank area of the nested clock-only screen once. Check that
   Breeze shows the empty password field without returning to the desktop.
   Do not click the submit button.
3. Check the terminal output for both `WL-0` and `WL-1` cache entries and
   `Nested locker is active`. An error or missing cache makes the visual
   run inconclusive; it is not evidence of a flash with a valid cache.

Record build commit, host session type, wallpaper, and pass/fail/not seen
for each output, plus whether the click revealed the prompt. Anything too
brief to judge is inconclusive. Do not equate a clean visual run with
frame-by-frame physical display measurement.
