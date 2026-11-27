# Plasma lock wallpaper handoff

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
  process (pidfd) to plasmashell's systemd service and D-Bus name before it
  offers the private channel. Anything else gets nothing.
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
cache before a new shell can be granted ("Lock wallpaper identity revoked").

## Checking a live login

```bash
journalctl --user -b -o short-precise | grep -E 'Lock wallpaper identity'
```

Expect "granted to shell PID" in both plasmashell and KWin shortly after
sign-in, and "revoked" when the session ends.

## More detail

- [PLAN.md](PLAN.md): vision, progress and exit checks
- [TRANSPORT.md](TRANSPORT.md): the private channel and buffer contract
- [STARTUP.md](STARTUP.md): grant, renewal and revocation design
- [INSTALL.md](INSTALL.md) and [DEVELOPMENT.md](DEVELOPMENT.md): build, test, install
- [VISUAL-CHECK.md](VISUAL-CHECK.md): manual visual checks
- `patches/`: KWin, plasma-workspace and kscreenlocker patches for Plasma 6.8.3
