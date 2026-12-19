# howhere7/moonpngshrink

Bounded, lossless optimization for static, non-interlaced PNGs (8-bit grayscale, grayscale-alpha, RGB, RGBA, and 1/2/4/8-bit indexed). Works on `native`, `js`, and `wasm-gc` targets with zero third-party Mooncakes runtime dependencies.

## Quick start

Install with `moon add howhere7/moonpngshrink@0.2.0` and import the package in `moon.pkg`.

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

## Capabilities in 0.2.0

- **Bounded decoding**: Validates IHDR, chunk lengths, CRCs, chunk order, and resource limits (`64 MiB` input, `12 Mi` pixels, `64 MiB` inflated scanlines, `4,096` chunks by default).
- **Exact palette & indexed re-optimization**: Converts low-color images (≤ 256 straight RGBA tuples, preserving hidden RGB under zero alpha) to 1/2/4/8-bit indexed PNGs, and re-optimizes existing indexed PNGs by removing unused entries, deduplicating identical RGBA entries, shrinking bit depth, trimming trailing opaque `tRNS` bytes, and safely remapping `bKGD` / `hIST`.
- **Deterministic presets & reports**: `Options::fast()`, `Options::default()`, and `Options::deep()` control candidate counts, work units, DEFLATE levels, and palette orderings (`AlphaFrequency`, `Luminance`, `Encounter`). Every accepted candidate is strictly smaller and re-decoded to verify straight RGBA pixels and preserved metadata.
- **Native CLI**: Supports both single-file mode and `--batch INPUT_DIR OUTPUT_DIR` directory mode with atomic publishing, conflict protection, and `schema_version: 2` JSON reports.

## Upgrading from 0.1.0

Use a preset and override individual fields to inherit the new `palette_orders` defaults. Report schema 2 records the selected palette order. An unchanged result contains the original bytes. Check `report.search_incomplete` separately from `report.status` because a verified smaller result can be returned even if the search ended early.

## License

Apache-2.0.
