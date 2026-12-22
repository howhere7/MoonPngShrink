# howhere7/moonpngshrink

Bounded, lossless optimization for static, non-interlaced PNGs (8-bit grayscale, grayscale-alpha, RGB, RGBA, and 1/2/4/8-bit indexed). The core library runs on `native`, `js`, and `wasm-gc` targets with zero third-party Mooncakes runtime dependencies.

## Quick start

Install with `moon add howhere7/moonpngshrink@0.2.1` and import the package in `moon.pkg`.

```text
import {
  "howhere7/moonpngshrink",
}
```

```moonbit nocheck
///|
pub fn shrink_default(
  input : Bytes,
) -> @moonpngshrink.Outcome raise @moonpngshrink.PngError {
  @moonpngshrink.optimize_png(input, @moonpngshrink.Options::default())
}

///|
pub fn shrink_fast(
  input : Bytes,
) -> @moonpngshrink.Outcome raise @moonpngshrink.PngError {
  @moonpngshrink.optimize_png(input, @moonpngshrink.Options::fast())
}

///|
pub fn shrink_deep(
  input : Bytes,
) -> @moonpngshrink.Outcome raise @moonpngshrink.PngError {
  @moonpngshrink.optimize_png(input, @moonpngshrink.Options::deep())
}
```

## Capabilities in 0.2.1

- **Bounded decoding**: Validates IHDR, chunk lengths, CRCs, chunk order, and resource limits (`64 MiB` input, `12 Mi` pixels, `64 MiB` inflated scanlines, `4,096` chunks by default). Rejects APNG, Adam7 interlacing, 16-bit inputs, 1/2/4-bit grayscale, and unknown critical chunks with `UnsupportedPng`.
- **Exact palette & indexed re-optimization**: Converts low-color images (≤ 256 straight RGBA tuples, preserving hidden RGB under zero alpha) to 1/2/4/8-bit indexed PNGs. Re-optimizes existing indexed PNGs by dropping unused entries, deduplicating identical RGBA tuples, shrinking bit depth, trimming trailing opaque `tRNS` bytes, and safely remapping `bKGD`, `hIST`, and grayscale-to-indexed `sBIT`. Keeps grayscale/gray-alpha `iCCP` profiles on their original color family and maps RGB/RGBA `bKGD` losslessly when space permits.
- **Deterministic presets & reports**: `Options::fast()`, `Options::default()`, and `Options::deep()` configure candidate counts, work units, DEFLATE levels, and palette orderings (`AlphaFrequency`, `Luminance`, `Encounter`). Only strictly smaller candidates that pass internal re-decode pixel and metadata checks are returned; otherwise the original bytes are returned unchanged. Reports use `schema_version: 2`.
- **Native CLI**: Available from the [source repository](https://github.com/howhere7/MoonPngShrink) for single-file and `--batch INPUT_DIR OUTPUT_DIR` modes with atomic publishing, symlink/overlap checks, conflict protection, and JSON reports.

## Upgrading from 0.1.0

Use a preset and override individual fields to inherit the new `palette_orders` defaults. Report schema 2 records the selected `palette_order`. An unchanged result contains the original bytes. Check `report.search_incomplete` separately from `report.status` because a verified smaller result can be returned even if the search ended early.

## Dependencies & references

- Runtime uses only `moonbitlang/core` (`buffer`, `compress/zlib`, Apache-2.0) — note `compress/zlib` is currently enabled via `allow-experimental-packages`.
- Implemented independently against the [W3C PNG Third Edition specification](https://www.w3.org/TR/png-3/). Full documentation, CLI examples, corpus manifests, and comparison scripts (`MoonPNG Guard`, `Pillow 10.4.0`, `Oxipng 10.2.1`) live in the [GitHub repository](https://github.com/howhere7/MoonPngShrink).

## License

Apache-2.0.
