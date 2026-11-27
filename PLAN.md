# Goal and progress

## Goal

Lock at once: hide desktop UI and block desktop input, with no black gap on
outputs that have a valid cached wallpaper. The prompt never waits for an image.
If the wallpaper's validity is uncertain, show black instead of stale pixels or
desktop content.

## Milestones

| # | Milestone | State | Remaining |
|---|---|---|---|
| 1 | Isolate and transport wallpaper pixels | Done: Plasma readback, two-output transport, other D-Bus owners rejected. The D-Bus copy is for tests only | |
| 2 | Order of the greeter transition | Done for sampled virtual presentations with Breeze, KDE's Next image and solid color (`3dce64d`). The transparent greeter fixed the flash that survived a loading timeout | No guarantee for opaque themes |
| 3 | Output changes | Virtual hotplug and resize pass: a new uncached output is black, an unchanged one keeps wallpaper, the first resized frame is black | Physical hotplug, other mode changes |
| 4 | Visible nested session | Passed with Breeze on both windows and with the custom lock screen on one ([check](VISUAL-CHECK.md)) | Native timing |
| 5 | Production transport and grant | Private SHM [channel](TRANSPORT.md) and managed [grant](STARTUP.md) done, tested headless and in VM guests, mixed 100%/150% scale included; running live | GPU sharing |

Unlock is out of scope and stays stock.

## Open

- Stable binding between shell screen and compositor output across replug.
- Retry of a publication ignored while locked.
- Cost of transfer and rendering; then decide on GPU sharing.
- Physical-display timing, physical hotplug, multi-GPU.
- Shell restart after a crash; lost or replaced user bus; reconnect; delayed
  authorization.

## Design choice

Delaying the greeter until its wallpaper loaded was wrong: it could delay the
prompt and still show black. Drawing the greeter over a safe lock background fits
the goal. Keep valid wallpaper where possible, go black where the output changed.

Test results do not show compatibility with opaque themes, and do not justify
changing authentication or unlock.
