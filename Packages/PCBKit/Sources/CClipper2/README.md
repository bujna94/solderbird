# CClipper2

[Clipper2](https://github.com/AngusJohnson/Clipper2) by Angus Johnson, a
polygon clipping and offsetting library, wrapped in a plain C API so Swift can
import it without C++ interop.

- Version: 2.0.1 (tag `Clipper2_2.0.1`, commit
  `21ebba05db8894f0c7217ad35ea518080f324946`)
- Source: https://github.com/AngusJohnson/Clipper2
- License: Boost Software License 1.0 (see `LICENSE`), compatible with the
  project's GPL-3.0-or-later.

## Layout

- `clipper2/` — unmodified copies of `CPP/Clipper2Lib/include/clipper2/*.h` and
  `CPP/Clipper2Lib/src/*.cpp` from the release. Don't edit these; update them by
  copying a newer release over them and changing the version above.
- `include/CClipper2.h` — the C API (the module's only public header).
- `CClipper2.cpp` — its implementation on Clipper2's int64 API.

Swift code uses this through `PolygonSet` in PCBCore rather than directly.
