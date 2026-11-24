# Production transport proposal

**Status: KWin endpoint, SHM fixture, and real Plasma publisher verified
on virtual outputs.** The headless test launcher passes the private socket
directly to the patched shell. The old RGB D-Bus transport is retained
for its separate reference smoke test. No production launch integration,
GPU sharing, or changes to the lock/unlock state machine were made.

## Existing code to build on (Plasma 6.8.3)

- Plasma Workspace's patched `shell/desktopview.cpp` isolates the
  wallpaper item with `DesktopView::grabWallpaperFrame()`. Qt Quick's
  asynchronous result is a CPU image, not an exported GPU texture.
- KWin's `src/wayland_server.cpp` uses `WaylandServer::createConnection()`
  to create a socketpair and an identified `ClientConnection`. The
  screen locker is an example of passing the client fd to a specific
  child (`KSldApp::setWaylandFd()` and `WAYLAND_SOCKET` in KScreenLocker
  `ksldapp.cpp`). Borrow the pattern, not the greeter's identity.
- KWin's `src/wayland/display.cpp` resolves a `wl_buffer` via
  `Display::bufferForResource()` (SHM, DMA-BUF, or single-pixel).
  `GraphicsBufferRef` (in `src/core/graphicsbuffer.h`) pins buffers;
  `SurfaceItemWayland`/ `SurfaceItem` show how the scene consumes buffer
  data and release points. `EglContext::importDmaBufAsTexture()` is an
  existing import path, not a synchronization or lifetime policy by itself.

## Private, wallpaper-only channel

Use a versioned private Wayland extension on a compositor-created
socketpair. For the first milestone the isolated launcher can start a
fixture producer and pass exactly one fd. The production session launcher
must explicitly provide that fd to its selected Plasma shell (or set up
that same connection on shell restart); normal systemd/D-Bus shell
activation does not automatically inherit it. Until that integration
exists, fail closed rather than granting access by process name, UID,
or a claim on the public socket. Do not pass the fd to plugins or unrelated
children. Plasma can keep its normal Qt Wayland connection; the producer
helper owns the private connection and creates wallpaper buffers on it.

Filter the extension global to the single registered `ClientConnection`;
check it again at bind/request time. Use a fresh connection and revoke the
old epoch on shell replacement. This trusts the designated shell to
produce wallpaper-only pixels; KWin cannot infer that provenance from
image bytes. Submit only the result of an isolated wallpaper render.
Never read back or reuse the desktop window, and do not put this buffer
in the window tree or route input through it.

## Output and buffer contract

1. KWin advertises a connection-local output token, generation, and
   required pixel size. The producer tags the async render at **start**
   and returns that token and generation with a `wl_buffer`. Names
   are diagnostic only. A changed output mapping (backend identity,
   geometry, pixel size, scale or transform) advances the generation;
   removal retires the token, including same-name reconnects. An unrelated
   output change does not invalidate a current slot.
2. At submission, validate ownership, token, generation, size, format,
   and allocation limits. Keep at most one ready cache per output and
   bound pending imports. Reject obsolete or unsupported submissions
   without replacing a good current cache. Ignore publication while
   locked in the first version; invalidate even while locked.
3. Track a wallpaper revision independently of the output generation.
   On a wallpaper change, removal, or transition to unsupported content,
   Plasma sends `invalidate(token, generation, newRevision)` on the same
   ordered connection before starting a new render. KWin accepts only a
   strictly newer revision for the current token and generation, updates
   the expected revision, clears the cache, and repaints if locked.
   Invalidation is allowed during lock even though publication is not.
   A render captures all three identifiers at start; Plasma cancels or
   drops old callbacks, and KWin rejects submissions whose revision is
   not the current one. Any pending import must check the same tuple
   again before becoming the ready cache. If no replacement is possible,
   leave the slot empty and show black. Start each new output generation
   with an empty cache and initial revision zero; a request for an old
   generation cannot invalidate the new slot.
4. First milestone: accept a full-size, opaque SHM buffer via KWin's
   SHM integration; copy with validated bounds into compositor-owned
   storage before releasing the client buffer. SHM contents cannot
   be assumed immutable merely because a ref exists. Use the existing
   image render path and schedule repaint when invalidating a shown cache.
   Keep the copy out of the lock path.
5. A later GPU implementation must wait for producer readiness before
   promoting a buffer, pin the import per render device and through
   every GPU use, and signal release only when all cache and in-flight
   references have retired. Reuse KWin's existing synchronization and
   release machinery where it matches; do not assume import success
   means rendering is complete. Verify with delayed acquire and release
   tests before exposing DMA-BUF in the private interface.
6. On owner disconnect, output invalidation, or no renderable buffer for
   the current generation, use black under the greeter. No wallpaper
   operation may defer desktop hiding, input blocking, or the prompt.
   The greeter continues normal alpha composition; opaque themes can
   still paint black. Do not retain a greeter frame for unlock here.

## Verified SHM milestone

The isolated `testPrivateWallpaperProducer` fixture feeds two distinct
SHM colors through the private endpoint with the greeter held back:

- A public connection cannot see or bind the wallpaper interface.
- With a valid buffer, lock presents the per-output fixture color, not
  desktop content; existing lock input and stacking tests still pass.
- A resize invalidates the affected cache; an old-generation publication
  and a token for a removed or reconnected output cannot repopulate it.
  The unchanged output survives the change; after unlock a new valid
  submission can repopulate the updated output.
- Without changing the output generation, cache revision A, delay a second
  render for A, and revoke it with revision B (wallpaper changed or gone).
  Release the delayed A submission while unlocked and verify that the
  next lock is black, not A, on that output. Submit B while unlocked and
  confirm the next lock uses B. Revoke B during lock with the greeter held
  back; verify black on that output and no effect on the other one.
- Wrong size/format is rejected, released SHM reuse cannot mutate the
  cached image, and disconnect drops both caches without affecting the
  lock. Black is expected where no valid cache remains.

The headless Plasma helper now exercises this channel end to end.
[Production startup and restart](STARTUP.md) has a source-checked
design, not an implementation. Durable screen association and retry
after ignored locked publications are also open. Measure transfer and rendering
costs before choosing a GPU transport. Physical-display review remains
separate; see [VISUAL-CHECK.md](VISUAL-CHECK.md).
