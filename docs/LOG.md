# Log

Dated results and dropped designs, newest first. Current state is in the
[README](../README.md).

- **Live:** the user's own session on a physical display.
- **Private runner:** `LOCK_TEST_PRIVATE=1` with the seven
  [real-shell scenarios](../DEVELOPMENT.md#real-plasma-publisher-headless), run
  in a solid color and a Next image variant.

## 2026-11-29

### VM guest rerun with `0ed81d4`

85 test runs (1 full build `2a6e278e` and 13 rounds), same guest settings:
80 passed.
- "Directory not empty": 0. Leftover stop logged in 387 of 389 scenarios,
  usually kactivitymanagerd, the greeter and 2 workers.
- Frame failures (928, 1027): 0. The grab retry never fired (0 "Lock
  wallpaper for" lines), so it is unproven. The leftover load was the more
  likely cause. The retry stays as a safety net.
- `setupWaylandConnection(Seat)` (lockscreen.cpp:246): 5. Each run took about
  5.2 s, one 5 s `QSignalSpy::wait()` in KWin's test helper. The first wait
  needs no server work, so likely CPU starvation: the VM ran at
  `CPUWeight=idle` on the host.
- Rerun of the same 13 rounds on `2a6e278e` with the host unit at normal
  weight: 78 of 78 passed, 0 at line 246 (idle weight: 4 of 78 in the same
  rounds). Fisher p ≈ 0.12, so suggestive, not proof. Guest CPU steal was not
  recorded. Decision: the package builds at idle weight and runs the gating
  tests at normal weight, with one retry.

## 2026-11-28

### VM guest flakes: leftover processes and a missed grab

Maintenance ran the gating tests 32 times in its VM guest (lock pin
`6919e80`, software GL, `/dev/udmabuf` only). 6 failed:

| Failure | Runs | Cause | Change |
|---|---|---|---|
| `rm: cannot remove …/tmp.XXXX: Directory not empty` after all 7 scenarios passed | 4 | Each scenario's greeter, plasmashell and activated services outlived it and kept writing into the temp dir. The next scenario's log starts with "The Wayland connection broke" from them. | `test-integration.sh` runs each test command in its own process group and kills what is left, also on SIGTERM. |
| late-grant: `framePixel(0)` invalid (lockscreen.cpp:1027) | 1 | Likely: `publishLockWallpaper()` skipped the grab because the window was not exposed yet, and nothing retried. No "would have passed" note, so no frame within 15 s. Untested | New `plasma-workspace-6.8.3-lock-wallpaper-retry`: retry every 250 ms for up to 10 s, and log the reason. |
| mixed-scale: `cachedLockWallpaper` 0x0 (lockscreen.cpp:928), old pin | 1 | Same as late-grant. Both were colour runs, which have no later "loading finished" signal to reschedule | Same |
| protocol: `setupWaylandConnection(Seat)` false (lockscreen.cpp:246) | 1 | Unknown. KWin test harness setup | None yet. Recheck after the leftover fix |

Both changes compile with the `d6abdc25` flags, and the full stacks apply in
order. Not yet rerun in the guest.

## 2026-11-27

### Test race: shell window before the greeter

In maintenance's VM guest (system user, no user session), `managed-denied`
failed 1 of 8 runs: `'greeter->isLockScreen()' returned FALSE`
(lockscreen.cpp:1084). The test took the first window added after the lock as
the greeter. The real plasmashell had painted 248 ms earlier and could add a
window first. Not a lock bug. The test now waits until a lock-screen window is
added. The KWin stack still applies in order, and the file compiles. Not yet
rerun in the guest.

### Live baseline confirmed

Maintenance build `20261127T202334-plasma6.8.3-qt6.12.1-4bdcfd79`. The logins at
21:06 and 21:07 were smooth, and lock and unlock worked. User observation,
recorded in the
[maintenance design](../../plasma-handoff-maintenance/DESIGN.md).

### Live install moved to maintenance

The session units start through the maintenance guard
(`90-plasma-handoff.conf`). It replaces the `90-lock-wallpaper.conf` drop-ins of
the [manual install](../INSTALL.md).

### Test race fixed (`a176662`)

- With `KWIN_LOGIN_VM_WALLPAPER` set (login handoff), 3 of 7 private scenarios
  failed in 3/3 runs. A desktop wallpaper change was not presented within 30 s.
- Cause: the startup wallpaper made the output non-black before Plasma had a
  desktop containment. Plasma dropped the test's `setWallpaper` ("containment not
  found"). Not a compositor bug.
- Fix: the test waits for Plasma's desktop windows. Both startup-wallpaper
  variants then passed 7/7 (maintenance run
  `20261127T152221-plasma6.8.3-qt6.12.1-bc406faa`).
- [Finding](../../plasma-handoff-maintenance/findings/2026-11-26-startup-wallpaper-blocks-desktop-update.md).

## 2026-11-26

### Readiness latch passed live (`f2f1ec6`, `0e0ab9d`)

At the 21:18:51 lock the image plugin reported `Loading` again, 3.2 s later.
Readiness stayed true and KWin kept the cache through unlock. No dim on lock. A
possible dim on unlock was the lock image's darkened strip; the frame did not
change.

- Fix: `ImageStackView` stays ready through `Loading` only for the same item,
  source, size, fill mode, color and blur that were last ready. Any real change
  still revokes.
- New `testLockWallpaperReadyWhileUnexposed` hides the view. It fails on the old
  QML and passes with the fix (`testimagefrontend` 9/9).
- Private runner 7/7 in both variants. Protocol suite 7 passed.

### Black screen on fast re-login (separate bug)

Logging in 8 s after a logout gave a black screen with no desktop. The new
session could not start while the old `graphical-session.target` was stopping.
Belongs to the [logout handoff](../../plasma-logout-handoff/README.md).

### Startup dim: cause found

Temporary logging (not committed): on a lock within seconds of login, the
wallpaper was cached, then cleared while locked.

| Clear at | After the lock |
| --- | --- |
| 20:44:12.11 | 0.35 s |
| 21:03:13.18 | 0.94 s |
| 21:09:01.82 | 2.8 s |

- KWin rejects submissions while locked, so the semi-transparent greeter showed
  over black until unlock.
- PowerDevil started after the first and last clears, which rules it out.
- Trigger: the image wallpaper's `lockWallpaperReady` dropped. Its
  `TransientImage` reported `Loading` with size, DPR, source and config
  unchanged. It does that whenever its window is not exposed.
- Likely route: KWin stops frame callbacks to the covered desktop, and a
  plasmashell still drawing at startup is marked unexposed. That would explain
  why idle sessions never showed it.

### Delayed lock: no dim

- Login 20:34:36. Both grants by 20:34:38.5. PowerDevil started 20:34:43.5.
- First lock 20:36:04, unlock about 20:36:08. No dim on either.
- Conclusion: the dim is a startup-window effect, not a first-lock effect.

### Dim on the first lock and unlock

- Login 20:29:50. Both grants by 20:29:53.
- First greeter 20:29:58.28, about 0.3 s after PowerDevil reported "Started".
  PowerDevil had spent 4.5 s on a DDC/CI probe of the external monitor.
- First unlock about 20:30:03. Later locks (20:30:19, 20:30:32) looked fine.
- Suspects then: PowerDevil's startup brightness write over DDC/CI, or a lock
  before Plasma's first wallpaper submission (not logged). Superseded by the
  cause above.

### Grant recovery fixed (`0c66b5b`)

Code review found two ways to lose the grant for the whole session, so every lock
showed black:

1. An invalidation while systemd's `Subscribe` call was pending discarded the
   reply. QtDBus then rejected the duplicate signal hook on each retry.
2. A failed producer publication was never retried.

- Unfixed code: each injected fault (`PROBE_SUBSCRIBE_RACE`,
  `PROBE_PUBLISH_RETRY`) left both guest caches empty after 16 s.
- Fix: keep the hook, confirm `Subscribe` by call serial, drop lookups that
  predate confirmation, retry publication each second.
- With the fix (Qt 6.12.1, guest kernel 7.3.6-1) both caches filled.
- Also passed: the full managed sequence; display-manager valid, black and
  ungated modes; private runner 7/7 in both variants.
- Installed into both per-user prefixes with `*.bak-20261126-pre-identity-fix`
  backups (since removed). The 20:29:50 login above was the first one after this,
  and both grants were logged.

### Qt 6.12.1 rebuild passed live (`e0fe571`)

Symptom: after Qt went from 6.12.0 to 6.12.1, the user saw a very short
whole-screen black or dim when locking. CachyOS rebuilds were installed
2026-11-25 and 2026-11-26. It was not the switch to the separate lock image,
which darkens only the left 40%.

- The installed `plasmashell` was built against 6.12.0 and uses Qt private API.
- The running KWin was the combined
  [login-handoff test build](../../plasma-login-handoff/physical/README.md),
  already built against 6.12.1.
- All patched binaries were rebuilt against 6.12.1 from source trees verified
  against the patch stacks. Private runner 7/7 in both variants.
- Installed into both per-user prefixes with
  `*.bak-20261126-pre-qt6121-rebuild` backups (since removed).
- After the 20:10 login the running KWin and `plasmashell` matched the new builds
  byte for byte. Lock and unlock looked good. Not measured frame by frame.
- The suspected grant race depends on login timing, so one good session did not
  rule it out.

## 2026-11-25

### First live install passed (`24d2911`, `d6bcbe3`)

- Code at `705c718`, [per-user install](../INSTALL.md), stock packages left in
  place.
- After logout and login the wrapper, KWin and plasmashell ran from the per-user
  prefix.
- The user reported that lock worked. Not a frame-by-frame measurement or a
  compatibility claim.

## 2026-11-24

### Publisher detach (`705c718`)

- Dropping only the publisher resource clears its cache.
- A protocol fixture drops it while locked: both outputs turn black. A fresh bind
  publishes at revision 1 on the same connection.
- Windowed custom-theme check at this commit passed (`31aff13`): no black flash
  or visible handoff, prompt on the first click.
- 7 preflight checks passed. Both windowed outputs cached the Next wallpaper. The
  nested locker loaded the staged `LockScreenUi.qml`.
- Legacy test publisher. Native timing not checked.

### Display-manager guest (`2152963`, `fccb710`, `da369ae`)

Plasma Login Manager 6.8.3 autologin created a logind Wayland session with
service `plasmalogin-autologin`. The session target started the patched KWin and
Plasma units, and both caches filled. Three fresh boots ended locked:

| Mode | Result |
| --- | --- |
| valid | Readback matched the cache sample on each output |
| black (no publisher) | Both complete first frames black |
| ungated (no publisher, no first-frame hold) | Both greeters mapped |

- All modes: both greeter windows in the above layer; F8 press and release
  reached only the greeter.
- KWin admitted unlocked desktop surfaces on both outputs. After lock its draw
  filter admitted no non-greeter window surface.
- Virtual backend, no credentials entered, not timing measurements.

### Decision: revocation stays asynchronous (`b31a954`)

Atomic D-Bus name ownership and Wayland grant publication would need changes to
the login stack. Desktop windows and input stay excluded either way. Missing or
retired wallpaper gives black.

### Bus instance binding (`c0e09bf`)

Snapshots must match `GetId` on the Qt watch and session connections. A later
guest run rebuilt KWin and Plasma with this. It passed managed renewal,
wrong-owner denial, first-frame and input checks, and retirement while locked.

### Matched-runtime managed guest

Network-disabled CachyOS KVM guest from separately extracted, signature-verified
packages: Plasma and KWin 6.8.3, Qt 6.12.0, systemd 262.2, dbus-broker 37. Both
patched binaries ran in the real named user units with virtual outputs and
software rendering. No host desktop or configuration used.

| Commit | Result |
| --- | --- |
| `d965b95` | First shell cached `Virtual-0` and `Virtual-1`. On restart KWin retired its producer before the replacement cached either output. A second restart while locked retired that producer too; the new verified shell cached nothing in the 4 s locked observation. Ended locked. |
| `a2c5890` | A same-user `plasmashell --replace` in a transient unit held the shell bus name for the whole observation. Resolver rejected it; KWin retired the managed producer and accepted no cache. The managed unit then reclaimed the name and cached both outputs. |
| `2c2dbbc` | First-frame probe saw black: systemd repeated unchanged user-manager properties and the watcher retired a valid grant. Watcher (KWin and Plasma) now compares reported values with the active snapshot. Both first rendered frames then matched their caches before greeter mapping. No desktop keyboard focus; greeter above. Readback in memory, no image saved, no key injection. |
| `2f3a726` | System bus loss (activation masked, system broker killed): grant retired within the same whole-second timer tick. Plasma kept its PID; user bus still answered. Both drained first locked frames all black before greeter mapping; no desktop keyboard focus. Ended locked. |
| `c1146d5` | A guest-only gate held a finished refresh before KWin applied it. A real unmanaged `plasmashell --replace` changed the owner; KWin discarded the old result by epoch. Unmanaged shell cached nothing. A later managed shell cached both and its first locked frames matched. One ordering only. |
| `6062ea5` | After greeter mapping, injected F8 press and release reached only the greeter's Wayland keyboard resources, confirmed at server dispatch. |
| `de26dc9` | Greeter dispatch held: valid first locked samples on both outputs, then a managed shell restart gave a black underlay sample on each. Ended locked. Does not measure the greeter's own pixels or timing. |

### Managed grant: wiring and probes

| Commit | Probe | Result and limit |
| --- | --- | --- |
| `101bf40` | Wiring | Opt-in, compiled only with libsystemd. Adds the `managed-denied` scenario |
| `fab034f` | Identity monitor | Fedora guest: old shell → no identity → new shell over a guest-only restart. The live image's shell stalls on SIGTERM at times, so a guest-only drop-in limits the stop phase to 5 s. Monitor retirement and renewal only, no grant or cache effect |
| `fb23962` | Identity resolver | Fedora guest: same wrapper and compositor before and after a managed shell restart, new shell matched, disposable alternate bus denied |
| `4fe36e3` | System manager anchor | Looked up as the graphical live user; shell rejected as a wrong candidate; anchor matched before and after a shell restart. Point in time only |
| `5c28901` | Existing-connection rebind | `desktop-grant`, below |
| `606c83d` | Late globals | Below |

**Existing-connection rebind.** The scenario used the real shell on Qt's borrowed
display, with no `wl_display_dispatch` and no read notifier.

- Withdraw the first grant and rebind on the same connection. A retained old
  resource cannot change the new cache.
- Color and image passed the first locked frame, keyboard isolation and greeter
  stacking, and ended locked.
- The child is selected by fixture PID, reconnect is disabled, and the compositor
  is not authenticated. No socket or pixels crossed D-Bus.

**Late globals.** libwayland 1.26.0 probe with two accepted peers identified by
PIDFD.

- Verified selection, late advertisement, removal and advertisement to the
  successor. The non-owner saw no producer global.
- Binding and process identity not covered.
- Changing the filter alone does not replay a hidden global to an existing
  registry. Hence a fresh global per grant.

### Dropped: producer FD delivered over session D-Bus

Reason: a same-UID `BecomeMonitor` connection receives the descriptor
(`f848cb7`). Replaced by authorizing Plasma's existing Wayland connection.

- On dbus-daemon 1.16.4 and dbus-broker 37 the monitor got the FD on 4/4 unicast
  callback messages (busctl from systemd 262.2). The receiver still checked
  caller and request.
- The monitor received the descriptor, not only the header. sd-bus resolves the
  wire index to the monitor's own FD.
- Synthetic socket, two private buses, no real wallpaper endpoint or host bus.
  The probe used callbacks, not method
  replies; do not assume either is confidential.
- Run: `bash prototype/probe-grant-monitor.sh`.

The proposal (`618ae7d`, `398fccc`):

- Session D-Bus carries only an FD reply; pixels stay on private Wayland SHM.
- Plasma registers its shell service, then asks KWin's unique bus owner for a
  producer FD. Bounded async retries never block shell or greeter.
- KWin authenticates the caller: process FD, `GetUnitByPIDFD`, MainPID of
  `plasma-plasmashell.service`, invocation ID. It replies with one end of a new
  socketpair.
- Plasma checks sender and KWin epoch, adopts the FD CLOEXEC and closes it on
  failure. Unbound grants expire.
- No FD in environment, named socket, FD store, file, replacement process or
  child. At most one endpoint per producer.
- The identity checks carried over to the current
  [design](../STARTUP.md#who-is-allowed-to-publish).

Callback variant (`1d16bb9`), dropped with the same monitor result:

- Keep both KDE bus identities on Qt. Send only the FD, as a unicast call to the
  shell.
- The shell checks the sender and consumes a single-use, epoch-bound request. An
  acknowledgement is not a grant.
- `prototype/probe-grant-callback.cpp` confirmed CLOEXEC delivery and rejection
  of wrong sender, wrong request and replay. It did not cover manager watchers,
  revalidation or revocation.

Constraint found on the way: Qt 6.12's
[`QDBusMessage::service()`](https://github.com/qt/qtbase/blob/v6.12.0/src/dbus/qdbusmessage.cpp)
is empty for method replies (confirmed with a local `GetUnitByPIDFD` call). Do
not drop the sender check or use Qt internals. sd-bus exposes the sender. A
second sd-bus connection does not have the KDE service's unique name.

### Other rejected grant routes

- Inherit the FD from KWin: needs KWin as shell supervisor, or a trusted launch
  broker and different systemd ownership.
- Global activation environment or shared FD store: stale or unrelated
  recipients.
- Access by ordinary Wayland socket or well-known bus name: others can discover
  them.
- Launcher passes the FD to the shell (`0c16788`, first transport proposal):
  systemd and D-Bus activation do not inherit it. Kept for test fixtures only.

Upstream search: the
[screen greeter](https://github.com/KDE/kscreenlocker/blob/v6.8.3/ksldapp.cpp)
gets a private socket from the launcher that owns it. The
[managed shell service](https://github.com/KDE/plasma-workspace/blob/v6.8.3/shell/plasma-plasmashell.service.in)
has nothing comparable. A bounded search found no wallpaper-only pre-greeter
handoff or managed shell grant to reuse.

### Identity prerequisites: Fedora KDE Live guest (`fb8343a`, `57b899b`)

Plasma and KWin 6.8.1, systemd 262, dbus-broker 37. Fedora 45 checksum signature
and ISO digest checked.

- Each bus owner's `ProcessFD` resolved with `GetUnitByPIDFD`.
- Wrapper and compositor were different processes in one KWin service invocation.
- The shell was MainPID of its unit before and after an explicit restart. PID,
  owner and invocation ID changed, and the old owner stopped resolving. The
  compositor was unchanged.
- A fresh libwayland connection to the normal socket reported the wrapper MainPID
  via `SO_PEERPIDFD`: same unit and invocation as the compositor.
- The manager call was pinned to its unique name; sd-bus verified the reply
  sender.
- Not covered: the patched 6.8.3 integration, restart on failure.
- QEMU 11.1.3 ran from signed distro packages extracted into the build cache, no
  host install. QMP `query-kvm` reported `enabled: true`, `present: true`. The
  GTK module is listed by `-display help`.

### Identity prerequisites: Qt peer probe (`2efbf1f`)

Host setup: CachyOS, Linux 7.3.5, Qt 6.12, systemd 262, virtual KWin 6.8.3
wrapper.

- `QNativeInterface::QWaylandApplication` exposes the display.
- `wl_display_get_fd()` with `SO_PEERPIDFD` identified the wrapper, not the
  compositor child, and rejected another process.
- A disposable D-Bus daemon reported `ProcessFD` for both services.
- The host user manager exposes `GetUnitByPIDFD` (read-only introspection).
- A read-only helper run confirmed the three expected mappings on the host.
  Nothing was restarted.
- Ran in the isolated 6.8.3 wrapper setup, not inside Fedora. Not covered:
  production bus implementation, unit and invocation mapping, shell restart under
  a real user manager.

### Real Plasma publisher

All seven real-shell scenarios passed with solid color and image wallpapers and
the patched QML staged (state at the end of this date).

- **Headless (`088605e`, `58da137`, `58378fd`, `bf7719d`).** The real shell
  publishes through the private endpoint, D-Bus pixel transfer disabled.
  Keyboard isolation and greeter stacking checked with the publisher connected.
  Each scenario exits while locked.
- **Late attach (`e5c1303`).** Views publish when the grant arrives after they
  have rendered.
- **Mixed scale fixed (`f01bffe`).** The 150% output had no cache. Qt Quick
  already multiplies the logical grab target by the device pixel ratio, so a
  scaled target applied it twice. With a logical target, 100% and 150% get
  correctly sized frames on the first locked presentation.

### Windowed checks

**Breeze, `f01bffe` (`1ea1769`): passed.** Plasma Wayland host, Next image.

- Desktop UI disappeared, wallpaper stayed, no black flash in either nested
  window.
- First click showed an empty password field; no credentials entered.
- Seven preflight passes, `WL-0` and `WL-1` cached, `Nested locker is active`.
- Legacy test publisher.

**Custom lock screen, `5bf9130` (`79f2f86`): passed on the observed window.**

- The user recognized their lock screen. No black flash, prompt on the first
  click.
- Stock Next wallpaper on purpose. The other output and native timing not
  verified.
- A virtual smoke run also resolved the staged `LockScreenUi.qml` and cached two
  wallpapers.

## 2026-11-21

### Private SHM transport (`2272e55`, `d48d8bb`, `b5d3787`)

Solid color and Breeze/Next runs each 7 passed, 0 failed. Both KWin patches,
reapplied to a clean 6.8.3 index, matched the built source. Only the fixture used
the private connection at this point. No visible session or host capture.

### Decisions (`c4db63e`)

- **Dropped for production: RGB frames over D-Bus.** A bounded CPU copy through a
  bus method is a test transport only. It remains for the smoke test.
- **Unlock stays stock.** Keeping a greeter frame needs its own review: what is
  retained, and when desktop input returns.

Transport spec (`0c16788`, `943bf25`): private channel, generations, revisions.
Current form: [TRANSPORT.md](../TRANSPORT.md).

### Virtual transition checks

- **Breeze click (`f81c5f0`).** An isolated click showed the empty password field
  within the 450 ms observation window. Session stayed locked; no password entry
  or authentication.
- **Full-frame capture (`e1fe493`).** Breeze/Next, 95 locked frames over both
  outputs. No fully black frame on the cached output. 7 initial locked frames
  fully black on the uncached output, as expected. The blue test window showed
  only in the unlocked reference. The contact sheet showed the clock over the
  cached background before the Next image arrived. No host display captured.
- **Nested smoke test (`54eba67`).** Passed with Next. Frames not captured or
  judged; prompt responsiveness not checked.
- **Output changes (`8e5120e`, `2081c9e`).** Virtual add, remove and resize with
  the greeter held back. A new uncached output is black and unaffected wallpaper
  survives. The first frame at a new size is black instead of stale. Color and
  Breeze/Next passed.

### Transparent greeter underlay (`3dce64d`)

With Breeze/Next the sampler saw black on the cached output with the stock
greeter and with the 400 ms loading gate. With the transparent greeter, three
image runs and three color runs passed, including keyboard and stacking checks.
Samples, not full frames or physical outputs.

### Dropped: delay greeter mapping while the wallpaper loads (`51ac393`)

Reason: it could delay the prompt and still show black.

- A greeter view with `loading=true` mapped when loading cleared, or after about
  400 ms.
- Switch `KSCREENLOCKER_EXPERIMENTAL_WAIT_FOR_WALLPAPER=1`, patch
  `kscreenlocker-6.8.3-wait-for-wallpaper.patch` (removed).
- `testWallpaperHandoff` passed with loading cleared after 100 ms and never
  cleared.

## 2026-11-20

- **Plasma-to-KWin handoff over D-Bus (`21a96fe`).** Framebuffer test:
  - blue desktop window before lock;
  - wallpaper instead of it with the greeter held back;
  - black on an uncached output;
  - greeter pixels after release, desktop after unlock.

  Upstream keyboard and stacking tests passed. Patched Plasma published both
  virtual outputs. KWin rejected a cache clear from another D-Bus owner.
- **Wallpaper-only readback (`925cdc8`).** `plasmashell` and `shelltest` built on
  CachyOS with Qt 6.12; both selected tests passed. No distro packages or live
  settings changed.
- **Qt Quick prototype (`4615fef`; its proposal page `index.html` was removed on 2026-11-27, see git history).** Qt 6.12, KWin 6.8.3
  virtual backend, private bus. Passed (`bash prototype/test-nested.sh`): UI
  removal, retained wallpaper while the source changes, per-output readiness,
  black fallback. Client snapshots only.
  - Dropped design: KWin switches from wallpaper to greeter on a complete greeter
    frame. Replaced by drawing the greeter transparently over the wallpaper.
