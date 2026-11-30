# SwiftTerm, vendored

SwiftTerm 1.99.3 (https://github.com/migueldeicaza/SwiftTerm, tag `v1.99.3`, MIT, see `LICENSE`)
with Splashdown's changes, applied in this order:
- `../../patches/swiftterm-1.99.3-frames.patch`: drawing fewer frames, with tests (2026-11-26).
- `../../patches/swiftterm-1.99.3-hidden-surfaces.patch`: a terminal out of every window gives back its
  Metal drawables (2026-11-28).

Only the library and its build-info plugin are kept. To update: check out a newer tag, apply the
patches, and copy the same folders here again.
