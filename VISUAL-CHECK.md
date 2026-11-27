# Visual check in nested windows

Lock a nested two-window session and watch it. It does not replace or lock the
host compositor, install anything or record. It checks the visible windowed path,
not native DRM scanout or monitor timing. Run it only when you are at the display
and watching.

It uses the **D-Bus test publisher**, not the private channel, and test
wallpaper and settings, not your live lock-screen configuration.

Past results, including live ones, are in [docs/LOG.md](docs/LOG.md).

## Run

Needs the [patched builds](DEVELOPMENT.md#build) and the private locker prefix.
From the project directory, in a terminal on the host Wayland session (Bash; set
paths for your build):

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

In Fish, assign with `set build_root "$HOME/.cache/plasma-handoff-6.8.3"`.

1. Wait for the virtual tests to finish.
2. The nested desktop appears. It locks about 2 s after both wallpaper caches are
   ready.
3. The windows close after 4 s of lock. Ctrl+C aborts.

Do not type or submit credentials.

## With your own lock screen

Add this to the command above:

```sh
LOCK_TEST_SHELL_PACKAGE="$HOME/.local/share/plasma/shells/org.kde.plasma.desktop"
```

The terminal must report `Greeter resolved the staged LockScreenUi.qml`. This run
stays locked for 10 s.

## Observe

1. Watch each window from desktop to lock. Desktop UI disappears at once, the
   wallpaper stays behind the greeter, no black flash. If the windows overlap,
   repeat and watch the other; a hidden window has not passed.
2. Click once on a blank area of the clock screen. Breeze should show the empty
   password field without returning to the desktop. Do not click submit.
3. The terminal shows cache entries for `WL-0` and `WL-1` and
   `Nested locker is active`. Without both the run is inconclusive, not evidence
   of a flash.

## Record

Add to [docs/LOG.md](docs/LOG.md):

- build commit, host session type, wallpaper;
- pass, fail or not seen for each output;
- whether the click showed the prompt.

Anything too brief to judge is inconclusive. A clean run by eye is not a
frame-by-frame measurement of a physical display.
