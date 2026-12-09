# CLZFSE

The decoder half of Apple's reference LZFSE implementation, version 1.0
(https://github.com/lzfse/lzfse, BSD 3-Clause, see LICENSE), unmodified.

The Mac reads the part library's LZFSE-compressed pack with Foundation; the
browser build (WebAssembly) has no LZFSE, so it decodes with this instead.
Only the decoder is vendored: the pack is written on the Mac.
