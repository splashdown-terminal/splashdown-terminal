# SwiftTerm, vendored

SwiftTerm 1.99.3 (https://github.com/migueldeicaza/SwiftTerm, tag `v1.99.3`, commit `282c3c3a932b55c129628876b70f37d993af1615`, MIT, see `LICENSE`)
with Splashdown's changes, applied in this order:
- `../../patches/swiftterm-1.99.3-capture.patch`: draws one frame on request, for pictures of a covered window.
- `../../patches/swiftterm-1.99.3-frames.patch`: drawing fewer frames, with tests (2026-11-26).
- `../../patches/swiftterm-1.99.3-hidden-surfaces.patch`: a terminal out of every window gives back its
  Metal drawables (2026-11-28).
- `../../patches/swiftterm-1.99.3-untrusted-output.patch`: the screen checksum query (DECRQCRA) never reads the
  screen, more kinds of files are not opened from a link, and only kinds known to be harmless open at once (2026-12-22).

Only the library and its build-info plugin are kept. To update: check out a newer tag, apply the
patches, and copy the same folders here again.
