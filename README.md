# Plasma lock wallpaper handoff

> **Moved.** The patches from this repo now live in [plasma-handoff](https://github.com/Ryu-CZ/plasma-handoff), the product repo. This repo keeps the research history and dated results.

Lock the screen without a black flash. KWin keeps a private copy of each
monitor's desktop wallpaper, made by plasmashell. When the session locks, KWin
draws that copy **under** a transparent lock screen at once, so the wallpaper
never disappears.

## Where it fits

Four projects each own one handoff of the screen. The goal is that the
screen never shows black between them.

```mermaid
flowchart LR
    A["Desktop session"] -- "log out" --> B["Login screen<br/>(greeter)"]
    B -- "sign in" --> C["Session start<br/>(splash → desktop)"]
    C --> A
    A -- "lock (Meta+L)" --> D["Lock screen"]
    D -- "unlock" --> A

    classDef lock fill:#dbeafe,stroke:#2563eb
    classDef login fill:#dcfce7,stroke:#16a34a
    classDef logout fill:#fef3c7,stroke:#d97706
    class D lock
    class C login
    class B logout
```

| Handoff | Project |
|---|---|
| Desktop ⇄ lock screen (blue) | **plasma-lock-handoff** (this repo) |
| Sign-in → desktop (green) | plasma-login-handoff |
| Logout → login screen (amber) | plasma-logout-handoff |
| Building, testing and installing the session patches (lock, login); rollback. The logout holder is only checked | plasma-handoff-maintenance |

## The pieces

```mermaid
flowchart LR
    subgraph shell["plasmashell (patched)"]
        WP["Desktop wallpaper"] --> PUB["Lock wallpaper publisher<br/>renders the wallpaper alone,<br/>one image per monitor"]
    end
    subgraph kwin["KWin (patched)"]
        AUTH["Identity check<br/>is this the real session shell?"]
        CACHE["Per-monitor cache<br/>(token, generation, revision)"]
        UNDER["Lock underlay<br/>cached image, or black"]
    end
    GREET["Lock screen greeter<br/>kscreenlocker (patched):<br/>transparent background"]

    PUB -- "private Wayland channel<br/>(only after grant)" --> CACHE
    AUTH -. "grant / revoke" .-> PUB
    CACHE --> UNDER
    UNDER -- "drawn below" --> GREET
```

- **Only the real shell may publish.** KWin matches the Wayland client's
  process (pidfd) to plasmashell's systemd service and D-Bus name. Only then
  does it offer the private channel. Anything else gets nothing.
- **The image is the wallpaper only**, rendered separately. It is never a
  screenshot of the desktop, so no windows or notifications can leak into
  the lock screen.
- **When in doubt, black.** A changed monitor, a stale image or a lost
  publisher all give black under the greeter. Locking is never delayed to
  wait for an image.

## Timeline

```mermaid
sequenceDiagram
    autonumber
    participant S as plasmashell
    participant K as KWin
    participant G as Lock greeter
    participant U as User

    Note over S,K: Session start
    S->>K: connects (normal Wayland client)
    K->>K: verify identity (pidfd ↔ systemd unit ↔ D-Bus owner)
    K-->>S: grant private channel
    Note right of K: journal: "Lock wallpaper identity granted to shell PID"
    loop for each monitor, and again on every wallpaper change
        S->>K: wallpaper image (token, generation, revision)
        K->>K: validate and keep as that monitor's cache
    end

    Note over U,G: Lock
    U->>K: Meta+L (or idle / lid)
    K->>K: hide desktop and block input immediately
    K->>K: draw cached wallpaper (black if none valid)
    K->>G: start greeter
    G-->>U: password prompt drawn on top, transparent background
    Note over U,G: wallpaper never leaves the screen

    U->>G: password
    G->>K: unlock
    K-->>U: desktop again
```

When plasmashell restarts or exits, KWin revokes the grant and clears the
cache ("Lock wallpaper identity revoked"). Only then can a new shell get one.

## Status (2026-11-27)

Tested on CachyOS with Plasma 6.8.3. "Virtual" means KWin's virtual backend, in
a private test session or a VM. Details: [docs/LOG.md](docs/LOG.md).

| What | State | Evidence |
|---|---|---|
| Live lock and unlock | Works | Maintenance build `…4bdcfd79`, Qt 6.12.1; logins at 21:06 and 21:07. By eye |
| Lock within seconds of login | Works | Fix `f2f1ec6`; one live lock on 2026-11-26 hit the trigger and kept the wallpaper |
| Wallpaper on the first locked frame, input kept off the desktop, greeter on top | Works | Virtual: private runner 7/7 (color and image), protocol suite 7 passed |
| Mixed 100% / 150% scale | Works | Virtual |
| Monitor add, remove, resize | Works: changed monitor is black, others keep wallpaper | Virtual only |
| Grant renewal after a managed shell restart; impostor shell denied | Works | VM guest |
| System bus lost | Black, as designed | VM guest |
| Recovery from a failed systemd `Subscribe` or publication | Works | Fix `0c66b5b`, VM guest with injected faults |
| Custom lock theme | Passed on one nested window | Nested windows, test publisher |
| Wallpaper change, monitor change or shell restart **while locked** | **Black until unlock** | No new frames are accepted while locked |
| Physical-display timing, frame by frame | Untested | |
| Physical hotplug, other mode changes, multi-GPU | Untested | |
| Shell restart after a crash; lost or replaced user bus; reconnect; delayed authorization | Untested | |

## Check a live system

```bash
journalctl --user -b -o short-precise \
    | grep -E 'Lock wallpaper identity|systemd Subscribe failed|Cannot watch systemd'
```

| Journal line | Meaning |
|---|---|
| `Lock wallpaper identity granted to shell PID` | Expected from both plasmashell and KWin a few seconds after sign-in |
| `Lock wallpaper identity revoked` | Normal at session end. Otherwise the shell stopped or a check failed; with no later grant, locks are black |
| `systemd Subscribe failed on …` | Retried with the next identity lookup |
| `Cannot watch systemd unit changes from …` | The unit watch could not be set up |

A grant does not prove that a frame was cached: caching is not logged. To check
that, lock with **Meta+L**: the wallpaper should stay while windows disappear,
and the prompt should appear on the first click.

## Install and undo

Both take effect at the next login and leave system packages untouched.

| Way | Steps | Undo |
|---|---|---|
| Maintenance guard (used on the live PC) | [plasma-handoff-maintenance INSTALL.md](../plasma-handoff-maintenance/INSTALL.md) | `~/.local/lib/plasma-handoff/plasma-handoff rollback` (previous build), or `mkdir -p ~/.config/plasma-handoff && touch ~/.config/plasma-handoff/disabled` (stock) |
| Manual, one account | [INSTALL.md](INSTALL.md) | Remove the two `90-lock-wallpaper.conf` drop-ins |

Broken graphical login: **Ctrl+Alt+F3**, sign in, run the undo, log in again.

## Known limits

- **Wallpapers:** only the color plugin and static or vector images from the
  image plugin. Anything else gives black.
- **Opaque lock themes** that paint their own black background hide the wallpaper.
- **Managed systemd Wayland session only.** Classic startup, an unmanaged shell
  (including `plasmashell --replace`) or a user bus other than
  `/run/user/UID/bus` gives black.
- **No frame while locked.** A cleared cache stays black until unlock.
- **A new or changed monitor** is black until a new frame is cached.
- **Frame size:** at most 8192 px per side and 40 MiB.
- **CPU copy** over shared memory, not GPU sharing. Cost not measured.
- **Revocation is asynchronous.** The bus name can change owner after the last
  check.
- **No defence** against someone who can modify the systemd units, the bus or the
  Plasma binaries, or inject into those processes.
- **Unlock** is stock KWin behaviour.
- **Version-bound:** Plasma 6.8.3 patches using Qt private API. Rebuild after a
  Plasma or Qt update. The maintenance guard starts stock when its build no
  longer matches; automatic rebuilds were not enabled on 2026-11-27.

## More

| File | Contents |
|---|---|
| [PLAN.md](PLAN.md) | Goal, progress, open work |
| [TRANSPORT.md](TRANSPORT.md) | Private channel and buffer rules |
| [STARTUP.md](STARTUP.md) | Grant, renewal, revocation; acceptance tests; VM guests |
| [DEVELOPMENT.md](DEVELOPMENT.md) | Patch stack, build, tests |
| [INSTALL.md](INSTALL.md) | Manual install and rollback |
| [VISUAL-CHECK.md](VISUAL-CHECK.md) | Check by eye in nested windows |
| [docs/LOG.md](docs/LOG.md) | Dated results and dropped designs |
| `patches/` | KWin, plasma-workspace and kscreenlocker patches |
