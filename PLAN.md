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
3. **Verify output changes.** The virtual resize regression passed: the
   first resized presentation fell back to black rather than reusing stale
   wallpaper. The current implementation clears all output caches on an
   output configuration change. Hotplug and preserving unaffected caches
   remain follow-ups, not validated behavior.
4. **Try a visible nested session.** Windowed smoke test passed: both
   nested outputs accepted wallpaper and the private locker reported active.
   Full-frame review of the separate virtual run confirmed no fully black
   frame on the cached output and no visible test desktop after lock.
   A separate virtual click check revealed Breeze's empty password field
   without unlocking or entering credentials. Physical-output timing is
   deferred until the user is at the display.
5. **Decide production and unlock scope.** Use the results to decide what
   needs work on transport, theme compatibility and output lifecycle.
   Design the reverse handoff separately, without delaying or weakening lock.

## Vision check

The mapping delay was the wrong abstraction: it could delay the prompt yet
still show a black frame. Compositing the greeter over a safe lock background
fits the vision better. Output lifecycle comes next because a visually smooth
transition is not worth showing stale or misassociated pixels. Recheck this
tradeoff after the nested test.

See [development notes](DEVELOPMENT.md) for build and test commands.
