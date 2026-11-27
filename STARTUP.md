# Grant, renewal and revocation

How KWin decides which process may publish lock wallpaper, and when it takes
that right away. The channel itself is in [TRANSPORT.md](TRANSPORT.md).

Status: implemented and opt-in; runs live through the
[maintenance project](../plasma-handoff-maintenance/README.md).

## Scope

- One systemd-managed Plasma Wayland session per user bus.
- Does not change who starts KWin or Plasma. Neither waits for wallpaper.
- No grant for classic startup, an unmanaged shell, an ambiguous compositor
  identity or missing authorization primitives. The normal lock screen still
  works.
- Not solved: durable output IDs, resubmission after a lock.

## Switches

Compiled only with libsystemd.

| Variable (`=1`) | Process |
| --- | --- |
| `KWIN_EXPERIMENTAL_MANAGED_LOCK_WALLPAPER` | KWin |
| `PLASMA_EXPERIMENTAL_MANAGED_LOCK_WALLPAPER` | plasmashell |
| `KSCREENLOCKER_EXPERIMENTAL_WALLPAPER_UNDERLAY` | KWin (the greeter inherits it) |

The legacy test publisher excludes the managed path: KWin stays unmanaged if
`KWIN_EXPERIMENTAL_LOCK_WALLPAPER_SHELL` is set, Plasma if
`PLASMA_EXPERIMENTAL_LOCK_WALLPAPER=1`. Plasma also skips it when it was given a
`WAYLAND_SOCKET` or a test descriptor.

## How stock 6.8.3 starts

| Piece | Behaviour |
| --- | --- |
| `login-sessions/plasmawayland.desktop.cmake` | Starts `startplasma-wayland` through `plasma-dbus-run-session-if-needed` |
| `startkde/startplasma.cpp::startPlasmaSession` | systemd path: `plasma-workspace-wayland.target` requires KWin and the workspace target, which requires `plasma-core.target`, which wants `plasma-plasmashell.service`, ordered after KWin. No parent-child FD path |
| `plasma-kwin_wayland.service.in` | Runs the wrapper with `--xwayland`; the wrapper owns `org.kde.KWinWrapper`, creates the listening socket, passes it to KWin (`--wayland-fd`) and exports `WAYLAND_DISPLAY` (`src/helpers/wayland_wrapper/kwin_wrapper.cpp`) |
| KWin | Owns `org.kde.KWin` (`src/dbusinterface.cpp`). Authenticate this peer; the wrapper's PID is not the compositor |
| `shell/plasma-plasmashell.service.in` | `plasmashell --no-respawn`, `Type=dbus`, `BusName=org.kde.plasmashell`, `Restart=on-failure` (3 starts per 60 s). A restart is a new process |
| `shell/main.cpp` | `KDBusService` registers the shell name before `corona.init()`. `--replace` takes over the name, not an FD or service invocation. With respawn allowed the shell uses KCrash; the GL failure path can start a detached shell |
| Classic startup | `plasma_session` starts `kwin_wayland_wrapper` and phased autostart (`startkde/plasma-session/startup.cpp`); plain `plasmashell`. No grant |

Only a restart through the service manager is a supported replacement. A
standalone `plasmashell --replace` or a detached shell gets no grant.

## Who is allowed to publish

KWin authorizes plasmashell's **existing** Wayland connection. No descriptor or
pixel crosses D-Bus.

1. KWin takes a process FD for every Wayland client when it accepts the
   connection (`wl_client_get_fd` → `SO_PEERPIDFD`) and holds it.
2. A worker thread resolves an identity snapshot (below).
3. KWin checks that the verified compositor is itself (PID and session-bus
   name). It picks the one connection whose process is the verified shell.
4. It creates a new producer global visible to that connection only. A new
   global is needed because changing the filter does not announce a hidden one
   to an existing registry.
5. Plasma binds the global after its own checks.

No grant if two connections match, if more than 1024 clients are connected, or if
any live client could not be tracked. A failed publication is retried every
second.

### Identity snapshot

`prototype/managed-identity.{h,cpp}`; the patches carry copies. All of these must
hold, otherwise there is no grant:

| Check | Requirement |
| --- | --- |
| User bus | Address is exactly `unix:path=/run/user/UID/bus` |
| System bus | `/run/dbus/system_bus_socket`; environment overrides ignored |
| Bus sockets | Kernel peers are the socket-activating managers: PID 1 for the system bus, the user manager for the user bus |
| Managers | Unique owners pinned; system manager is root PID 1 |
| User manager | Root manager's `GetUnitByPIDFD` puts it in active `user@UID.service` as MainPID |
| Shell | Owns `org.kde.plasmashell`; **MainPID** of active `plasma-plasmashell.service` |
| Compositor | Owns `org.kde.KWin`; inside `plasma-kwin_wayland.service` (need not be MainPID) |
| Wrapper | Owns `org.kde.KWinWrapper`; MainPID of the same KWin unit invocation; not the compositor process |
| Every process | Bus `ProcessFD`, matching PID and UID, still alive |
| Every reply | Sender is the pinned owner, including property replies |
| End of lookup | Owners unchanged |

- Never fall back to a numeric PID, UID, executable name, caller-supplied PID or
  well-known name alone. Unit membership is required separately, so owning a
  `Type=dbus` name is not enough. A user-bus name is not the trust anchor.
- Manager queries use sd-bus, because Qt 6.12 reports no sender on method
  replies.
- Fail closed if a bus path, bus policy, root manager, process FD or manager API
  is missing or unusable.
- A second D-Bus connection with another unique name, or a reconnected Qt
  display, inherits no authorization.
- Trusted: kernel, root file system, system bus, both managers, unit
  configuration, user bus, managed binaries.

### Plasma's own checks

Before binding, and on every identity change:

- Its session-bus unique name is the verified shell owner and its PID matches.
- The peer of the connected Wayland socket (`wl_display_get_fd` →
  `SO_PEERPIDFD`) is the verified wrapper.
- Exactly one producer global is announced, and `wl_shm`.

It binds through Qt's registry notifications and never dispatches Qt's display
itself.

### Keeping it valid

A snapshot is a point in time. The monitor
(`prototype/managed-identity-monitor.{h,cpp}`) retires it on:

- a bus name owner change;
- exit of a held process;
- a changed `ActiveState`, `MainPID` or `InvocationID` on the three units
  (repeats of the current values are ignored);
- loss of either bus (stays off until the desktop starts again);
- no successful refresh for 3 s (refresh every 1 s; a result older than 1.7 s is
  discarded).

Also:

- Results from an older epoch are dropped.
- `GetId` on both watch connections and on the application's session connection
  must match the snapshot's buses. A unique name means nothing on another bus.
- No grant from the snapshot that started the systemd `Subscribe`. The
  subscription is confirmed by call serial, then a fresh lookup is required.
- A unit or property change never turns a failed check into permission without a
  new evaluation.

## Attaching the publisher after a late grant

The grant can arrive after `ShellCorona` has created and drawn the desktop views.

- A session-local controller is created before `corona.init()`. Its connection
  and grant epoch are readable on the GUI thread.
- Each Wayland desktop view subscribes at construction and reads the current
  state.
- On attach, a view reads announced outputs and listens for new ones.
- It rechecks its current containment and wallpaper readiness, then captures. No
  settings or screen change is needed.
- Capture only for a matching output once a static wallpaper is ready.
  Unsupported or ambiguous content produces no frame.
- On detach or replacement: stop the timer, cancel grabs, disconnect signals,
  clear per-view output state.
- A finished capture is submitted only if grant epoch, output generation and
  wallpaper revision are unchanged. Never to a new connection, never over D-Bus.

A renewed grant uses the same path. Frames ignored while locked are not retried.

## Revocation and renewal

On owner change, process exit, bus or manager loss, service stop or restart, or
connection loss, KWin on its event thread:

1. clears the authorization;
2. invalidates the cached images;
3. withdraws the producer global.

- Plasma's normal Wayland connection stays open. (The test socket path still
  disconnects.)
- Withdrawal does not revoke bound resources by itself. KWin refuses requests
  from a retired resource, so they cannot change the cache.
- Old global IDs and resources gain nothing from a new grant.
- Withdrawn globals are kept for binds in flight. KWin refuses a new global while
  16 are still uncollected.
- Epochs stop a late disconnect from removing a new grant.
- Process FDs and bus watches are needed because a stray duplicate of a socket
  can delay Wayland EOF.
- Renewal needs a newly verified managed shell and starts with an empty cache.
  Nothing is carried over.
- Black if the service hits its start limit, a manager lookup fails, or no frame
  is published.
- While locked, retirement still clears the cache and every submission is
  rejected, also from a new shell. If the greeter paints its own background, only
  the underlay disappears.
- Prompt timing, input filtering, authentication and unlock are unchanged.

**Revocation is asynchronous, on purpose.** Making D-Bus ownership and Wayland
publication atomic would mean changing the login stack. The lock boundary does
not depend on it. Desktop windows and input stay excluded. Missing or retired
wallpaper gives black, without delaying the greeter.

Rejected ([details](docs/LOG.md#dropped-producer-fd-delivered-over-session-d-bus)):

- Producer FD over session D-Bus: a same-user bus monitor receives it.
- FD inherited from KWin: KWin would have to supervise the shell.
- Global activation environment or FD store: stale or unrelated recipients.
- Access by Wayland socket or bus name alone: anyone can find them.

## Current acceptance matrix

Use disposable guests and isolated builds. Every lock case ends locked. Do not
save private pixels or request unlock. Run details are in
[docs/LOG.md](docs/LOG.md#matched-runtime-managed-guest).

| Case | Verified | Not covered |
| --- | --- | --- |
| Managed startup | Plasma Login Manager 6.8.3 autologin: session target starts the patched units, both caches fill. The explicit-unit runner covers lifecycle | |
| Late grant, stale resources | `desktop-grant`: late announcement, rebind, stale requests rejected. Protocol fixture: publisher resource dropped while locked gives black on both outputs; a new bind publishes at revision 1 | Delaying production authorization |
| First locked frame and input | Both outputs, wallpaper and black fallback, keyboard isolation, greeter on top. Guest: first pre-greeter frames match the cache, no desktop focus, injected F8 reaches only the greeter | |
| Display-manager lock | 3 boots (valid, black, ungated) ended locked; only greeter windows drawn after lock | Native timing |
| Restart while unlocked | Old producer retired before the replacement fills both caches | Automatic restart on crash |
| Wrong or missing authority | Unmanaged bus: black. Same-user `--replace` outside the unit: denied, old producer retired, managed shell can return | |
| System bus loss | Grant retired in the same whole-second tick; both first frames black; user bus and Plasma PID unaffected | |
| Pending lookup | Result held, owner changed: old result discarded, unmanaged shell cached nothing, next managed shell worked | Other orderings |
| `Subscribe` and publish recovery | Injected faults emptied both caches for 16 s before the fix, both fill after it | |
| Unexposed desktop during lock | `testLockWallpaperReadyWhileUnexposed` fails on old QML, passes now; confirmed live | A real revocation during lock is still black until unlock |
| Restart while locked | Retired, no new cache in 4 s; black underlay on both outputs | Greeter's own pixels, timing |
| Bus identity | IDs checked on the watch and application connections | Replacement bus, abrupt user-bus loss, reconnect. The same-bus owner can change after the last check |

Grants and revocations log under `org.kde.lockwallpaper.identity`.

## Probes

None of these changes the host session.

### Wayland peer identity

Virtual compositor, temporary home and runtime directory, private bus without
activation. No shell, lock or systemd units.

```sh
root="$HOME/.cache/plasma-handoff-6.8.3"
ninja -C "$root/kwin-build" kwin_wayland_wrapper
c++ -std=c++20 -Wall -Wextra -Werror $(pkg-config --cflags Qt6Gui wayland-client) \
    prototype/probe-wayland-peer.cpp -o "$root/probe-wayland-peer" \
    $(pkg-config --libs Qt6Gui wayland-client)
bash prototype/probe-wayland-peer.sh "$root/kwin-build/bin" "$root/probe-wayland-peer"
```

### Late global

Does not test binding or process identity.

```sh
tmp=$(mktemp -d)
cc -std=gnu17 -Wall -Wextra -Werror prototype/probe-wayland-late-global.c \
    -o "$tmp/probe" $(pkg-config --cflags --libs wayland-client wayland-server)
XDG_RUNTIME_DIR="$tmp" timeout 10 "$tmp/probe"
rm -rf "$tmp"
```

### Descriptor visibility on D-Bus

Shows why FD delivery over D-Bus was dropped.

```sh
bash prototype/probe-grant-monitor.sh
```

### Fedora KDE guest

Needs the verified [Fedora KDE Live](https://fedoraproject.org/kde/download/)
ISO and a relocated QEMU (`qemu/usr`) in the cache. The
launcher rechecks the ISO digest and uses a private serial console, read-only
media, no network and no persistent guest storage. The restart script refuses to
run without the guest's DMI marker. It tests the identity prerequisites, not the
patched 6.8.3 build.

```sh
bash prototype/probe-fedora-guest.sh "$HOME/.cache/plasma-handoff-6.8.3/vm"
```

### Matched-runtime managed guest

CachyOS KVM guest with the patched binaries in the real user units.

1. Prepare the QEMU and keyring cache.
2. Build KWin, Plasma and the locker against the same Qt version.
3. Apply `patches/kwin-6.8.3-managed-wallpaper-guest-trace.patch` last and
   rebuild KWin.
4. Stage the image QML and locker prefix as in
   [DEVELOPMENT.md](DEVELOPMENT.md#real-plasma-publisher-headless).
5. Stage and run:

```sh
build="$HOME/.cache/plasma-handoff-6.8.3"
bash prototype/probe-stage-managed-guest.sh "$build/vm" "$build"
bash prototype/probe-managed-guest-run.sh "$build/vm"
```

Staging takes packages, including the guest kernel, from the host's current sync
database. The staging helper reflects the tested package set but has not been run
end to end as a single command.

The guest has a private serial console, a read-only payload disk and a
disposable overlay on the system image. The runner shuts down QEMU only.

Set one of these on the staging command to isolate a scenario:

| Variable | Scenario |
| --- | --- |
| `PROBE_SYSTEM_BUS_LOSS=1` | System bus dies |
| `PROBE_LOOKUP_RACE=1` | Owner changes with a lookup pending |
| `PROBE_LOCKED_REVOCATION=1` | Shell restart while locked, greeter held |
| `PROBE_SUBSCRIBE_RACE=1` | Injects an invalidation into KWin during the first `Subscribe`; both caches must still fill |
| `PROBE_PUBLISH_RETRY=1` | Injects a refused first publication; both caches must still fill |
| `PROBE_DISPLAY_MANAGER=1` | Plasma Login Manager autologin, with `PROBE_DISPLAY_MANAGER_MODE=valid`, `black` or `ungated` |

Display-manager mode logs in a disposable account through the stock
`plasma.desktop` → `startplasma-wayland` entry. The harness starts neither KWin
nor Plasma by hand; unit drop-ins select the patched binaries and a two-output
virtual backend. No credentials are entered.

- `valid`: drains presentations and briefly holds greeter dispatch.
- `black`: the same, publisher disabled.
- `ungated`: publisher disabled, no drain or hold; checks stacking and keyboard.

None of these measures timing.
