# Private wallpaper channel

How wallpaper pixels get from plasmashell into KWin: a private Wayland extension,
`kwin_lock_wallpaper_v1`, carrying shared-memory buffers. Who may use it is in
[STARTUP.md](STARTUP.md).

Status: implemented; used live through the managed grant; tested on virtual
outputs. No GPU buffer sharing. No change to the lock/unlock state machine.

## Rules

- The global is visible to one compositor-selected connection, checked again at
  bind and on each request. A public connection can neither see nor bind it.
- Live: Plasma's normal Wayland connection after the managed grant.
- Test fixtures only: `WaylandServer::createLockWallpaperConnection` creates a
  CLOEXEC socketpair with one filtered client and refuses a second owner. The
  launcher passes exactly one descriptor, which Plasma takes before normal
  startup. Losing that client clears its tokens and cache
  (`LockWallpaperProducer`).
- Never grant by process name, UID or a claim on the public socket. Without a
  grant, no wallpaper.
- Do not pass a producer descriptor to plugins or unrelated children.
- A new connection or grant starts with new tokens and an empty cache.
- KWin trusts the selected shell to send wallpaper only; it cannot tell from the
  pixels. Plasma submits only an isolated wallpaper render, never the desktop
  window. The buffer is not in the window tree and takes no input.

## Protocol

| Message | Direction | Arguments |
| --- | --- | --- |
| `output` | KWin → shell | token, generation, width, height, name (diagnostic only) |
| `removed` | KWin → shell | token |
| `submit` | shell → KWin | token, generation, revision, `wl_buffer` |
| `invalidate` | shell → KWin | token, generation, newer revision |
| `destroy` | shell → KWin | drops the resource and clears its cache |

## Outputs, generations, revisions

- Tokens belong to one connection. Removing an output retires its token, also
  when an output with the same name comes back.
- A change of backend output, geometry, pixel size, scale or transform advances
  the generation. A new generation starts at revision 0 with no pixels. A change
  on one output does not affect the others.
- A wallpaper change, removal or switch to unsupported content makes Plasma send
  `invalidate` with a newer revision. It goes on the same ordered connection,
  before the next render.
- A render records token, generation and revision when it **starts**. Plasma
  drops old callbacks; KWin rejects anything that is not current. A request for an
  old generation cannot touch the new one.
- KWin keeps at most one ready image per output. A rejected submission leaves a
  good cache alone.
- While locked: `submit` is ignored, `invalidate` still works (and repaints).

## Buffers

| Property | Limit |
| --- | --- |
| Type | `wl_shm`, opaque XRGB8888 |
| Size | Exactly the announced pixel size |
| Dimensions | ≤ 8192 per side, ≤ 40 MiB |
| Stride | ≥ width × 4 |

- KWin copies into its own memory before releasing the buffer. Later writes
  cannot change the cache. The shell waits for `wl_buffer.release` before reuse.
- KWin reads the SHM descriptor directly, so a truncated file rejects the
  submission.
- The copy happens at submission, never in the lock path.
- Plasma starts a capture 250 ms after the last change.

## Failure

The greeter maps normally with an alpha buffer. Uncovered pixels show KWin's
wallpaper or black, never the desktop. The prompt waits for no loading signal.

Owner disconnect, invalidation or no image for the current generation: black
under the greeter. No wallpaper step may delay hiding the desktop, blocking input
or showing the prompt. An opaque greeter theme still paints over the underlay. No
greeter frame is kept for unlock.

## Tests

`testPrivateWallpaperProducer` feeds two SHM colors with the greeter held back:

- A public connection cannot see or bind the interface.
- Lock shows each output's fixture color, not the desktop; input and stacking
  tests pass.
- Invalid size, format and truncated storage are rejected.
- Writing to released SHM does not change the cache.
- Resize invalidates that output and leaves the other. Old-generation, removed
  and reconnected tokens cannot refill it. A new submission after unlock can.
- Cache revision A, delay a second render of A, invalidate with B. The late A is
  rejected and the next lock is black.
- A submitted B shows on the next lock. Invalidating B during lock gives black on
  that output only.
- Dropping the publisher resource, or disconnecting, gives black while the
  session stays locked.

The first newly rendered locked frame is checked on both outputs after draining
in-flight unlocked frames. The real-shell tests are in
[DEVELOPMENT.md](DEVELOPMENT.md#real-plasma-publisher-headless).

## Open

- Stable binding between the shell's screen and the compositor output across
  replug.
- Retry of a publication ignored while locked.
- Transfer and render cost: measure before choosing a GPU transport.
- Physical-display review: [VISUAL-CHECK.md](VISUAL-CHECK.md).

### Requirements for a GPU transport (not built)

- Bound pending imports. Check token, generation and revision again before an
  import becomes the cache.
- Wait for producer readiness before promoting a buffer; a successful import does
  not mean rendering is complete.
- Pin the import per render device and through every GPU use; release only when
  all cache and in-flight references are gone.
- Reuse KWin's synchronization and release code where it fits.
- Test delayed acquire and release before exposing DMA-BUF.

## KWin and Plasma 6.8.3 code it builds on

| Code | Use |
| --- | --- |
| `shell/desktopview.cpp`, `DesktopView::grabWallpaperFrame()` (patched) | Isolates the wallpaper item. Qt Quick's async grab is a CPU image, not a GPU texture |
| `src/wayland_server.cpp`, `WaylandServer::createConnection()` | Socketpair and identified `ClientConnection` |
| `KSldApp::setWaylandFd()`, `WAYLAND_SOCKET` (`ksldapp.cpp`) | Pattern for handing a socket to one child (the greeter) |
| `src/wayland/display.cpp`, `Display::bufferForResource()` | Resolves SHM, DMA-BUF or single-pixel buffers |
| `GraphicsBufferRef` (`src/core/graphicsbuffer.h`) | Pins buffers |
| `SurfaceItemWayland`, `SurfaceItem` | How the scene consumes buffers and release points |
| `EglContext::importDmaBufAsTexture()` | Existing import path, without a sync or lifetime policy |
