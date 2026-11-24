# Lock wallpaper handoff: vision and progress

## Vision

Lock immediately: hide desktop UI and block desktop input without a black
interstitial on outputs with a valid cached wallpaper. Keep the prompt
available without waiting for an image to load. If the wallpaper's validity
is uncertain, prefer black to stale pixels or desktop content. No changes
are tested against the live compositor.

## Plan and exit checks

1. **Isolate and transport wallpaper pixels.** Done in the prototype:
   Plasma readback and two-output transport passed. KWin rejects other
   D-Bus owners. The bounded CPU copy is experimental.
2. **Prove greeter transition ordering.** Done for sampled virtual
   presentations with Breeze, KDE's Next image and a solid color
   (`3dce64d`). The transparent greeter solved the flash that survived
   the loading timeout. This is not a guarantee for opaque themes.
3. **Verify output changes.** Virtual hotplug and resize passed. Adding
   an uncached output gave black; adding and removing it preserved wallpaper
   on the unchanged output. The first newly sized frame fell back to black.
   Physical hotplug and other mode changes remain unverified.
4. **Try a visible nested session.** Windowed smoke test passed: both
   nested outputs accepted wallpaper and the private locker reported active.
   Full-frame review of the separate virtual run confirmed no fully black
   frame on the cached output and no visible test desktop after lock.
   A separate virtual click check revealed Breeze's empty password field
   without unlocking or entering credentials. Physical-output timing is
   deferred until the user is at the display. The
   [windowed visual check](VISUAL-CHECK.md) passed on both nested outputs
   with Breeze. The user's usual theme and native timing remain unverified.
5. **Decide production and unlock scope.** Keep RGB-over-D-Bus as a test
   transport only. For production, prototype compositor-managed buffer
   sharing over a private, authenticated shell channel, with output
   generation tracking, explicit buffer lifetimes, and a safe fallback.
   The [transport proposal](TRANSPORT.md) defines the first milestone:
   an isolated private Wayland endpoint with a SHM fixture and lifecycle
   tests. The fixture and real Plasma publisher now pass on two headless
   outputs with legacy D-Bus pixel transfer disabled, including mixed
   100%/150% scaling. The user's custom lock screen passed the nested
   visual check on the observed output. The [startup design](STARTUP.md)
   covers opt-in managed grant/renewal on the existing Wayland connection.
   A matched-runtime guest verified managed restart renewal, stale
   lookup rejection after a real owner change, matching first locked
   frames on two outputs, and black fallback after system-bus loss.
   A separate locked-restart probe confirmed black underlay samples
   after retirement on both outputs, with greeter dispatch held for readback.
   Plasma Login Manager autologin also passed valid, black, and ungated
   lock cases on the virtual backend. Authorization revocation remains
   asynchronous. Native timing, physical outputs, GPU sharing and unlock
   remain separate.

## Vision check

The mapping delay was the wrong abstraction: it could delay the prompt yet
still show a black frame. Compositing the greeter over a safe lock background
fits the vision better. The output tests confirmed the intended compromise: keep valid
wallpaper where possible, go black where the output mapping changed.
The windowed smoke test and virtual captures support the lock design, but
do not justify deploying it, assuming compatibility with opaque themes,
or changing authentication or unlock behavior.

See [development notes](DEVELOPMENT.md) for build and test commands.
