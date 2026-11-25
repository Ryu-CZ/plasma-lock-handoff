# Lock handoff visual checks

## Main-session check

**Result: passed for the user's machine.** The patched 6.8.3 build
(`705c718` code) was enabled using the [per-user install](INSTALL.md),
leaving stock packages in place. After logout and login, the wrapper, KWin
and Plasma Shell were confirmed running from the per-user prefix.
The user tried the lock and reported it worked. This is a practical
check on that setup, not frame-by-frame measurement or a compatibility claim.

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
