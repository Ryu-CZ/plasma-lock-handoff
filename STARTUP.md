# Private wallpaper startup and restart design

**Managed authorization design; late attachment implemented.** First target: a single, systemd-managed
Plasma Wayland session per user bus. Do not change who starts KWin or
Plasma, or make either wait on wallpaper. Classic startup, unmanaged
shells, ambiguous compositor identity, and missing authorization
primitives get no wallpaper grant. The normal lock screen still works.
This scope does not solve durable output IDs or resubmission after lock.

## What starts today (v6.8.3)

- `login-sessions/plasmawayland.desktop.cmake` starts
  `startplasma-wayland` through `plasma-dbus-run-session-if-needed`.
  `startkde/startplasma.cpp::startPlasmaSession` starts
  `plasma-workspace-wayland.target` on the systemd path. That target
  requires KWin and the workspace target; the latter requires
  `plasma-core.target`, which wants `plasma-plasmashell.service` and is
  ordered after the KWin service. This is not a parent-child FD path.
- KWin's `plasma-kwin_wayland.service.in` runs the wrapper with
  `--xwayland` and names `org.kde.KWinWrapper`; the actual compositor
  exports `org.kde.KWin` in `src/dbusinterface.cpp`. Authenticate the
  compositor peer, not the wrapper's PID as if it were the
  compositor. The wrapper creates the listening socket, passes it to
  KWin via `--wayland-fd` and exports its `WAYLAND_DISPLAY`
  (`src/helpers/wayland_wrapper/kwin_wrapper.cpp`).
- `shell/plasma-plasmashell.service.in` runs `plasmashell --no-respawn`
  with `Type=dbus`, `BusName=org.kde.plasmashell`, and
  `Restart=on-failure` (three starts per 60 seconds). A service restart
  runs a fresh process. In `shell/main.cpp`, `KDBusService` registers
  the unique shell name before `corona.init()`; `--replace` requests
  replacement of that name, not transfer of an FD or a service
  invocation. With respawn allowed the shell uses KCrash; the GL failure
  path can also start a detached shell. Neither path automatically
  authorizes that new process. For this feature, supported replacement
  is a restart through the service manager, not a standalone
  `plasmashell --replace`.
- Classic startup launches `plasma_session`, which starts
  `kwin_wayland_wrapper` and uses phased autostart
  (`startkde/plasma-session/startup.cpp`); the shell desktop entry runs
  plain `plasmashell`. No production grant on that path in this design.
- The existing fixture alone calls
  `WaylandServer::createLockWallpaperConnection`, hands the child an
  inherited FD and starts the shell. KWin creates a CLOEXEC socketpair,
  makes one end a filtered Wayland client, and refuses a second owner.
  `LockWallpaperProducer::setOwner` currently clears tokens and cached
  images on client destruction. Plasma consumes the inherited FD before
  its normal startup. None of that currently implements production
  renewal.

## Superseded FD-over-D-Bus proposal

**Do not implement this FD delivery path.** The monitor probe below
confirmed that a same-UID monitor can receive the descriptor under both
tested session bus configurations. The proposal remains here to document
the identity and lifecycle checks a replacement design still needs.

The proposal used **session D-Bus for a control-plane FD reply only**; wallpaper and
output events stay on private Wayland SHM. No D-Bus pixel method in
production. Keep the legacy and private producer paths mutually exclusive.

1. After registering its shell service and connecting to normal Wayland,
   Plasma asynchronously requests a producer FD, addressed to KWin's
   **unique bus owner**, not a movable well-known destination. KWin
   offers the method only on the supported Wayland boot path. Boilerplate
   startup ordering does not grant authority: wait for a usable scene
   and service manager state using bounded asynchronous startup retries,
   never block shell or greeter startup. No inherited FD in production
   and no FD in an environment, named socket, systemd FD store or file.
2. On both sides use the bus's authenticated sender/owner metadata,
   fetching connection credentials including a kernel process FD. Ask
   the trusted user systemd manager (`GetUnitByPIDFD`) which unit owns
   that still-live process. KWin requires the calling unique name to
   currently own `org.kde.plasmashell` and that process to be the
   **MainPID** of the active `plasma-plasmashell.service` invocation.
   Check numeric PID against the authenticated process FD's live PID;
   require unit membership independently so `Type=dbus` name ownership
   alone cannot confer authority. Capture the unit's InvocationID.
   Plasma requires the current `org.kde.KWin` owner to be live and in
   `plasma-kwin_wayland.service` (the compositor is in the wrapper's
   unit, not necessarily its MainPID). Obtain the peer process FD
   (`SO_PEERPIDFD`) from the already connected normal Qt Wayland socket:
   require that peer to be the trusted wrapper MainPID in the **same
   KWin unit invocation** as the D-Bus responder. This is a proposed
   check on the wrapper-owned listening path, not an assumption that
   the socket peer and compositor bus peer have the same PID. If Qt
   cannot expose the connected socket or the kernel does not report
   the expected wrapper peer, disable the feature. Reject inherited
   `WAYLAND_SOCKET` and other unsupported connection paths.
   Do not fall back to a numeric PID lookup alone, UID,
   executable name, caller-supplied PID, or well-known name alone.
3. Pin owner watches before taking snapshots. Revalidate ownership,
   invocation, unit membership and liveness at grant, and discard
   asynchronous results when their tracked epoch changes. Authorize at
   most one endpoint per active producer at a time. Treat the user
   manager, its unit configuration, the bus and managed binaries as
   trusted parts of the session; this does not protect against someone
   who can modify them or inject into those processes. Feature- and
   compatibility-test process FDs and manager APIs; absent or unusable
   credentials fail closed.
4. KWin creates a fresh socketpair and sends the peer FD in the unicast
   reply to the authenticated caller. Libwayland and the FD wrappers
   take ownership explicitly; close all temporary copies on success
   and error. Plasma checks the reply sender and current KWin epoch
   before adopting a CLOEXEC descriptor into its dedicated Wayland
   connection. Close on rejection, timeout, or construction failure;
   revoke grants that never bind by a bounded deadline. Never inherit
   the FD into detached replacements or subprocesses. No change to
   normal Qt Wayland or the greeter's separate connection.

## Attach the publisher after a late grant

`DesktopView` no longer depends on having a producer FD at construction.
The asynchronous grant can arrive after `ShellCorona` has created and
rendered the desktop views.

Create a session-local publisher controller before `corona.init()`. Its
current connection and grant epoch are observable on the GUI thread.
Every Wayland desktop view subscribes once at construction and immediately
reads the current state, so both existing and future views attach. On
attach, a view connects to that epoch's output announcements, refreshes
tracking of its **current** containment and wallpaper readiness, and
schedules the initial capture without needing a settings or screen change.
Check outputs already announced as well as later announcements; schedule
only on a current output match and once the current static wallpaper is
ready. Unsupported or ambiguous content still produces no frame.

On detach or replacement, stop the timer, cancel pending grabs, disconnect
per-connection signals, and clear the view's private output state. Each
queued capture completion must verify the same live grant epoch, output
generation, and wallpaper revision before submitting; never submit an old
grab on a new connection or fall back to D-Bus if the connection disappears.
The same initial-publication path runs for a renewed grant. This handles
late grants, not retry of publications ignored while locked.

## Revocation and renewal

Track the grant by unique bus name, process FD and unit invocation.
On owner change, process exit, loss of the bus/manager, service
stop/restart or private connection loss, retire the old grant on KWin's
event thread. Clear authorization, invalidate its cached images and
destroy its private Wayland client; bind/request checks must fail for the
old client as soon as the grant is retired. Guard callbacks with the
grant epoch so a late disconnect cannot remove a new grant. Process FD
readability and bus owner watches are needed even if a stray duplicate
of the socket keeps Wayland EOF from arriving. Watch unit state and
revalidate before granting to a new owner; simulate ordering/races in
the implementation tests rather than relying on one notification order.

Renew with a fresh connection and empty cache only after the new managed
shell passes verification. A standalone replacement invalidates the old
owner but does not qualify for a grant. If the service hits its start
limit, the manager lookup fails, or no usable frame is published, the
compositor uses black. No cache transfer between producers. If the
greeter is already painting its own background, producer loss only
removes the underlay. While locked, retirement still clears the cache
and all submissions remain rejected, including those from a freshly
authorized replacement. No change to prompt timing, desktop input
filtering, authentication, or unlock.

Alternatives: inheriting from KWin would require making KWin the shell's
supervisor or adding a trusted launch broker and changing systemd
ownership; a global activation environment or shared FD store risks
stale or unrelated recipients. The ordinary Wayland socket and a
well-known bus name are discoverable, not producer grants. A private
reply preserves native shell supervision without either global capability.

## Local prerequisite probe

On CachyOS (Linux 7.3.5, Qt 6.12, systemd 262), the virtual KWin 6.8.3
wrapper probe confirmed that Qt exposes the connected Wayland display via
`QNativeInterface::QWaylandApplication`. `wl_display_get_fd()` and
`SO_PEERPIDFD` identified the listener-owning wrapper, not the compositor
child, and rejected a different process. A disposable D-Bus daemon reported
`ProcessFD` for both services. Read-only introspection on the host user
manager confirmed it exposes `GetUnitByPIDFD`. This does not verify the
production bus implementation, the systemd unit/invocation mapping, or
shell restart under a real user manager.

From the repo, with the existing isolated KWin build:

```sh
root="$HOME/.cache/plasma-handoff-6.8.3"
ninja -C "$root/kwin-build" kwin_wayland_wrapper
c++ -std=c++20 -Wall -Wextra -Werror $(pkg-config --cflags Qt6Gui wayland-client) \
    prototype/probe-wayland-peer.cpp -o "$root/probe-wayland-peer" \
    $(pkg-config --libs Qt6Gui wayland-client)
bash prototype/probe-wayland-peer.sh "$root/kwin-build/bin" "$root/probe-wayland-peer"
```

The script uses a temporary home and runtime directory, a virtual
compositor and a private bus with no service activation. It does not
start the shell, lock a session, or start systemd units.

## Disposable VM preparation

Extracting signed distro QEMU packages into the local build cache worked
without installing host packages. QEMU 11.1.3 started with the relocated
firmware and reported `enabled: true` and `present: true` from QMP
`query-kvm`. The relocated GTK module is listed by `-display help`.
[Fedora KDE Live](https://fedoraproject.org/kde/download/) booted as a
Wayland guest (Plasma and KWin 6.8.1, systemd 262, dbus-broker 37).
The Fedora 45 release checksum signature and the ISO digest were checked.
The probe resolved each unique bus owner's `ProcessFD` with
`GetUnitByPIDFD`. The wrapper and compositor were different processes
in the same KWin service invocation. The shell matched the MainPID of
`plasma-plasmashell.service` before and after an explicit guest restart;
its PID, unique bus owner and invocation ID all changed, the old owner
no longer resolved, and the compositor identity stayed unchanged.
A fresh libwayland connection to the same normal socket also reported
the wrapper MainPID via `SO_PEERPIDFD`, and its process FD resolved to
the same unit and invocation as the compositor before and after restart.
The manager call was pinned to its unique name and sd-bus verified
the reply sender. The separate Qt probe verified access to the native
Wayland socket in the isolated 6.8.3 wrapper setup, not inside Fedora.
This verifies the manager/bus prerequisites, not the patched 6.8.3
integration or automatic restart on failure.

To repeat with the cached verified ISO and QEMU prefix (`qemu/usr`):

```sh
bash prototype/probe-fedora-guest.sh "$HOME/.cache/plasma-handoff-6.8.3/vm"
```

The launcher rechecks the pinned ISO digest, uses a private serial
console and read-only media, and disables networking and persistent
guest storage. The restart script refuses to run without the disposable
guest's DMI marker. A read-only run of the identity helper also confirmed
the three expected mappings on CachyOS; no host restart was performed.

Upstream already passes a private Wayland socket to the
[screen greeter](https://github.com/KDE/kscreenlocker/blob/v6.8.3/ksldapp.cpp);
that launcher owns the greeter process. The
[managed shell service](https://github.com/KDE/plasma-workspace/blob/v6.8.3/shell/plasma-plasmashell.service.in)
has no analogous FD delivery. A bounded upstream search found no
existing wallpaper-only pre-greeter handoff or managed shell grant to reuse.

## Control-plane implementation constraint

Qt 6.12's [public `QDBusMessage::service()` implementation](https://github.com/qt/qtbase/blob/v6.12.0/src/dbus/qdbusmessage.cpp)
returns an empty string for method replies, confirmed with a local
`GetUnitByPIDFD` call. Do not omit the sender check or use Qt internals
to recover it. sd-bus exposes the sender, but opening a separate
sd-bus connection does not inherit the existing KDE service's unique
name. Simply moving the grant call there would violate the peer check.

One candidate keeps the two KDE bus identities on Qt and moves only
the FD delivery to a unicast callback to the shell. The receiver
checks the incoming call's authenticated sender and consumes a
single-use request bound to the current epoch. An acknowledgement is
not a grant. Use sd-bus for pinned user-manager queries where the reply
sender matters, not to impersonate either Qt bus identity. The isolated
`prototype/probe-grant-callback.cpp` confirmed CLOEXEC FD delivery and
rejection of a wrong sender, wrong request and replay. It does not
exercise the manager watchers, revalidation or cache revocation.

### Descriptor confidentiality result

`bash prototype/probe-grant-monitor.sh` uses a synthetic socket and
two private buses. On dbus-daemon 1.16.4 and dbus-broker 37, a same-UID
`BecomeMonitor` connection received a Unix descriptor on all four
unicast callback messages (systemd busctl 262.2). The intended receiver
still checked the caller and request. This is descriptor receipt, not
just header visibility: sd-bus resolves the wire index to the monitor's
received FD before printing it. No real wallpaper endpoint or host bus
was used. The runtime probe exercised callbacks, not method replies;
neither form is a suitable basis for assuming descriptor confidentiality.

## Replacement candidate: authorize the existing Wayland client

KWin can identify the client from the **accepted** socket
(`wl_client_get_fd` → `SO_PEERPIDFD`). This is the opposite direction
from Plasma's wrapper check. Capture the PIDFD when KWin accepts the
connection and hold it across async lookups. Match it to the live bus
owner's authenticated process, managed shell MainPID and unit invocation.
Do not let a D-Bus caller nominate a Wayland socket by a numeric PID
alone. If more than one normal connection qualifies, fail closed rather
than authorizing all of them or guessing which Qt is using.

The current KWin filtered display already tests producer ownership on
global visibility, while the producer checks the owner and resource at
bind and on requests. Create a fresh producer global **after** selecting
the authorized client: changing the filter alone does not replay a global
that was formerly hidden from an existing registry. A disposable
libwayland 1.26.0 probe identified two accepted socket peers by PIDFD,
then verified selection, late advertisement, removal and advertisement
to the successor while the non-owner saw no producer global. It does not
test binding or production process identity:

```sh
tmp=$(mktemp -d)
cc -std=gnu17 -Wall -Wextra -Werror prototype/probe-wayland-late-global.c \
    -o "$tmp/probe" $(pkg-config --cflags --libs wayland-client wayland-server)
XDG_RUNTIME_DIR="$tmp" timeout 10 "$tmp/probe"
rm -rf "$tmp"
```

Revoke authority and clear cached images **before** withdrawing the
global. Do not disconnect Plasma's Qt Wayland client: the normal display
must stay alive. Withdrawal does not revoke already-bound resources by
itself. Stale requests must not mutate the cache, and old global IDs and
resources must not acquire authority when a new grant is created. The
existing test socket can keep its disconnect behavior. Keep the legacy
test publisher mutually exclusive.

The isolated `desktop-grant` scenario now exercises the real shell on
Qt's borrowed display, without calling `wl_display_dispatch` or adding a
read notifier. It withdraws the first grant and rebinds on the same
normal connection; a deliberately retained old resource cannot change
the new cache. Both solid-color and image runs passed the first locked
frame, keyboard isolation and greeter stacking checks, and ended locked.
This test selects the child by its fixture PID, disables reconnect,
and does not authenticate the compositor. The production path needs
both auth and display lifetime handling before sending pixels. No
producer socket or wallpaper pixels crossed D-Bus in this scenario.

## Anchor the user manager in the system manager

A user-bus name is not the trust anchor. For the supported stock
systemd boot, connect to the root-controlled system bus at
`/run/dbus/system_bus_socket`, ignoring user environment overrides.
Pin the system manager's unique owner and require its bus credentials
to identify root PID 1. Resolve the selected user-bus manager's
`ProcessFD` through that system manager: require active
`user@UID.service`, with the live PIDFD identifying its MainPID.
Check each manager reply sender, including property replies. Treat the
root filesystem, kernel and system bus as trusted, and fail closed if
the path, bus policy, root manager, or credential APIs are unavailable.

The isolated Fedora guest probe performs this lookup as the graphical
live user, rejects the shell as a wrong candidate, and compares the
manager anchor before and after shell restart. This is a point-in-time
probe, not lifetime authorization. Production must pin both bus
lifetimes, revalidate process and invocation snapshots, and retire on
system- or user-manager loss; owner and service events are not atomic
with grants. Manager property and unit changes must never turn a
previously failed check into permission without a fresh evaluation.

Keep D-Bus name/manager queries and PIDFD identity separate from the
Wayland producer. Neither a second D-Bus connection with a different
unique name nor a reconnecting Qt display inherits authorization. The reusable worker in
`prototype/managed-identity.{h,cpp}` resolves a bounded identity
snapshot without using either GUI event loop. It restricts the user
bus to the standard per-user socket and checks that the system and
user bus sockets' kernel peers are the matching socket-activating
managers. An alternate user bus fails closed. The resolver retains
process FDs and compares live processes, MainPID, active state, and
invocation; replies from unexpected senders are rejected. In the Fedora
guest it resolved the same wrapper and compositor before and after
a managed shell restart, matched the new shell, and denied a disposable
alternate bus. A snapshot cannot replace ongoing watches.

The Qt monitor prototype watches bus names, relevant unit properties
and retained process FDs, drops asynchronous results from retired
epochs, and expires a snapshot if it cannot refresh it. Before accepting
a snapshot, the worker also checks `GetId` on the two Qt watch connections
and on the application's session connection. A missing or mismatched ID
rejects the snapshot; a unique name cannot carry authority across buses.
The disposable
Fedora test observed old shell → no identity → new shell during a
guest-only restart. The live image's shell sometimes stalls on SIGTERM,
so that test uses a guest-only runtime drop-in limiting the stop phase
to five seconds. This verifies monitor retirement and renewal, not a
producer grant or cache effect. The managed-grant patches wire the monitor into both 6.8.3 binaries.
KWin selects only one matching accepted socket and retires the
producer on identity loss. Plasma checks its own session-bus owner
and the current Wayland wrapper PIDFD before binding, using Qt's
registry notifications rather than dispatching the display itself.
Both are opt-in (`KWIN_EXPERIMENTAL_MANAGED_LOCK_WALLPAPER=1`,
`PLASMA_EXPERIMENTAL_MANAGED_LOCK_WALLPAPER=1`) and compiled only
with libsystemd. The standalone guest monitor test does not prove
managed grant success, compositor reconnect, or cache revocation
in a patched systemd-managed session.

## Matched-runtime managed guest

A network-disabled CachyOS KVM guest booted from separately extracted,
signature-verified packages (Plasma and KWin 6.8.3, Qt 6.12.0,
systemd 262.2, dbus-broker 37). Both patched binaries ran in the actual
named user units with virtual outputs and software rendering. No host
desktop or configuration was used.

The first shell populated `Virtual-0` and `Virtual-1`. KWin retired its
producer before the replacement cached either output. A second restart
while locked retired that producer too; the new verified shell did not
populate a cache during the four-second locked observation. The session
ended locked. A separate guest run also gave the shell bus name to a
same-user `plasmashell --replace` in a transient unit. Its PID held the
name throughout the observation, the resolver rejected it, KWin
retired the managed producer and accepted no cache from the replacement.
The expected managed unit then reclaimed the name and cached both outputs.
The managed first-frame probe initially saw black: systemd repeated
unchanged user-manager properties and the watcher retired a still-valid
grant. With KWin's watcher comparing the reported values against the
active snapshot, both first newly rendered frames matched their caches
before greeter mapping. Neither had desktop keyboard focus and the
greeter mapped above. Readback was in memory, with no image saved; this
does not measure native timing or inject keys. The same watcher change
is included in the Plasma patch. A later guest run rebuilt both KWin and
Plasma with the bus-ID checks and passed managed renewal, wrong-owner
denial, first-frame and input checks, and retirement while still locked.

For the cached QEMU/keyring setup, apply
`kwin-6.8.3-managed-wallpaper-guest-trace.patch` last and rebuild KWin.
Staging resolves packages, including the guest kernel, from the host's
current sync database. Build KWin, Plasma and the locker against the
same Qt version first. Stage the image QML and locker prefix as in
DEVELOPMENT.md. Then run:

```sh
build="$HOME/.cache/plasma-handoff-6.8.3"
bash prototype/probe-stage-managed-guest.sh "$build/vm" "$build"
bash prototype/probe-managed-guest-run.sh "$build/vm"
```

Set one of `PROBE_SYSTEM_BUS_LOSS=1`, `PROBE_LOOKUP_RACE=1`,
`PROBE_LOCKED_REVOCATION=1`, `PROBE_SUBSCRIBE_RACE=1` or
`PROBE_PUBLISH_RETRY=1` on the staging command to isolate that scenario.
The last two each inject one fault into KWin and require both caches to
fill anyway: an invalidation while the first systemd `Subscribe` call is
pending, or a refused first producer publication.

For a display-manager login, stage with `PROBE_DISPLAY_MANAGER=1` and
choose `PROBE_DISPLAY_MANAGER_MODE=valid`, `black`, or `ungated`.
Plasma Login Manager autologs in a disposable account through the stock
`plasma.desktop` → `startplasma-wayland` entry. The harness does not start
KWin or Plasma by hand; unit drop-ins select patched binaries and the
two-output virtual backend. No credentials are entered. The two readback
modes drain presentations and briefly hold greeter dispatch. Both
`black` and `ungated` disable the publisher. The `ungated` mode observes
stacking and keyboard dispatch without the drain or dispatch hold.
These are not timing measurements.

The guest boots with a private serial console, a read-only payload disk
and a disposable overlay on the system image. The runner shuts down
QEMU, not the host or the live session. The exact staging helper reflects
the tested package set but has not been run end-to-end as a single command.

## Current acceptance matrix

Use disposable guests and isolated builds. Each new lock case ends
locked. Do not save private pixels or request unlock.

| Case | Evidence and remaining work |
| --- | --- |
| Managed startup | Plasma Login Manager 6.8.3 created a logind Wayland session with service `plasmalogin-autologin`. The session target started the patched named KWin and Plasma units and both caches filled. The older explicit-unit runner remains available for lifecycle checks. |
| Late grant and stale resources | The isolated real-shell `desktop-grant` fixture verifies late announcement, rebind and rejection of stale requests on normal Wayland connections. A separate protocol fixture drops only the publisher resource while locked: both outputs turn black, and a fresh bind can publish at revision 1 on the same connection. Delaying production authorization has not been tested. |
| First locked presentation and input | Fixtures check both outputs, valid wallpaper and black fallback, keyboard delivery isolation and greeter stacking. The managed guest also checks first pre-greeter frames against the cached pixels, absence of desktop keyboard focus, and the greeter layer. After mapping, injected F8 press/release reached only the greeter’s Wayland keyboard resources, confirmed at server dispatch. |
| Display-manager lock handoff | Three fresh autologin boots ended locked. Valid readback matched the cache sample on each output; without a publisher, both complete first frames were black. KWin admitted unlocked desktop surfaces on both outputs and admitted no non-greeter window surface through its draw filter after lock. Both greeter windows were above-layer in all three modes, and F8 press/release went only to the greeter. The ungated run mapped both greeters without a cache or first-frame hold. |
| Explicit restart unlocked | The matched-runtime guest verifies old producer retirement before the replacement fills both caches. Automatic restart on crash is not covered. |
| Wrong or missing authority | The headless unmanaged bus test shows black fallback. The matched-runtime guest verifies that a same-user primary name owner outside the managed shell unit is denied, the old producer retires, and the managed shell can return. |
| System bus loss | In a separate guest run, masking activation and killing the system broker retired the grant within the same whole-second timer tick. Plasma retained its PID and the user bus still answered. Both drained first locked frames read back entirely black before greeter mapping; neither had desktop keyboard focus. The guest ended locked. |
| Pending resolution | A guest-only gate held a completed refresh before KWin applied it. When a real unmanaged `plasmashell --replace` changed the primary owner, KWin discarded the old result by epoch. The unmanaged shell filled neither cache. A subsequent managed shell filled both and its first locked frames matched. This tests an owner notification delivered before result application, not all orderings. |
| Subscribe and publish recovery | Code review found two ways to lose the grant for the whole session, so every lock showed black. In one, an invalidation while systemd's `Subscribe` call was pending discarded the reply, and QtDBus then rejected the duplicate signal hook on each retry. In the other, a failed producer publication was never retried. On the unfixed code, each injected fault (`PROBE_SUBSCRIBE_RACE`, `PROBE_PUBLISH_RETRY`) left both caches empty after 16 s. With the fix (2026-11-26, Qt 6.12.1, guest kernel 7.3.6-1), both filled. The fix keeps the hook, confirms `Subscribe` by call serial, drops lookups that predate confirmation and retries publication each second. In the same build, the full managed sequence and the display-manager valid, black and ungated modes passed, as did both private runner variants (7/7). Grants and revocations log under `org.kde.lockwallpaper.identity`. |
| Unexposed desktop during lock | Locking within seconds of login could clear the cache while locked, leaving black under the greeter until unlock. The image plugin's `TransientImage` reports `Loading` while its window is unexposed, and readiness treated that as a change. Plasma now stays ready through `Loading` for the item and inputs (source, size, fill mode, color, blur) that were last ready; any real change still revokes. `testLockWallpaperReadyWhileUnexposed` fails on the old QML and passes with the fix. The live session confirmed it (see [VISUAL-CHECK.md](VISUAL-CHECK.md)). A real revocation during lock still leaves black until unlock; there is still no republication while locked. |
| Remaining races | Bus IDs are checked on the actual watch and application connections. Replacement-bus testing, abrupt user-bus loss, and reconnect remain unverified. Owner notifications and revocation are asynchronous; the same-bus owner can change after the last check. |
| Restart while locked | The full guest sequence verifies retirement and no new cache in four seconds. A separate guest run held greeter dispatch, saw valid first locked samples on both outputs, then restarted the managed shell and read back a black underlay sample on each output after retirement. Both cases ended locked. The readback does not measure the greeter’s own pixels or production timing. |

For this personal prototype, keep the existing asynchronous revocation
rather than change the login stack to make D-Bus name ownership and
Wayland grant publication atomic. This does not relax the lock boundary:
desktop windows and input stay excluded, and missing or retired wallpaper
falls back to black without waiting to map the greeter.
