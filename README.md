# MoonPngShrink

MoonPngShrink searches for a smaller encoding of a static 8-bit RGB or RGBA PNG. It compares full file sizes and redecodes a candidate before using it. Straight RGBA samples, including hidden RGB under zero alpha, stay identical.

## Command line

Build with MoonBit `0.10.20+65efd5b93` and a native C toolchain.

```sh
git clone https://github.com/howhere7/MoonPngShrink.git
cd MoonPngShrink
moon run cmd/main --release -- input.png output.png
moon run cmd/main --release -- --max-candidates 6 --max-work 40000000 input.png output.png
```

Use a new output path. Successful calls write either the smaller checked PNG or the original bytes. The command writes one JSON report with file sizes, candidate sizes and strategies, the selected candidate, work used, elapsed milliseconds, and the reason for the decision. Set `--no-palette` to search only the source representation. A zero search budget verifies the input and copies the original bytes.

| Exit code | Result |
| --- | --- |
| 0 | Optimized or unchanged. See `status`, `reason`, and `search_incomplete`. |
| 2 | Invalid options |
| 3 | Malformed PNG |
| 4 | Unsupported PNG feature or resource limit |
| 5 | File read, output conflict, or output write failure |

## Library

Import `howhere7/moonpngshrink` as `@moonpngshrink`. The byte API works on native and JavaScript.

```moonbit
pub fn shrink_png(
  input : Bytes,
) -> @moonpngshrink.Outcome raise @moonpngshrink.PngError {
  @moonpngshrink.optimize_png(input, @moonpngshrink.Options::default())
}
```

`Outcome` contains `bytes` and `report`. Reports use a deterministic work budget and expose each attempted filter, DEFLATE level, representation and file size. A candidate marked `verified` passed the internal pixel and metadata check when it improved the best result so far.

## Format and preservation

- Input supports non-interlaced static RGB and RGBA at 8 bits per channel. RGB transparency keys are supported. APNG, Adam7, grayscale, indexed input and 16-bit input return an unsupported-format error.
- Output uses the original color type or an exact 1-, 2-, 4- or 8-bit palette. Palette entries distinguish different alpha values even when RGB matches.
- Known color, physical-dimension and text chunks are carried forward with their original bytes and ordering. Existing palette dependencies and other representation-dependent chunks keep the source color type. Unknown ancillary chunks marked unsafe to copy force a byte-identical result.
- The default input limits are 64 MiB of file data, 12 Mi pixels, 64 MiB of inflated scanlines and 4,096 chunks. Default search uses up to 24 candidates, 768 Mi work units and DEFLATE levels 6 and 9. The current toolchain supplies zlib compression and decompression through its Apache-2.0 core library.

## License

[Apache-2.0](LICENSE).
