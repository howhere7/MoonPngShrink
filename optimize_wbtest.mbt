///|
fn fixture_rgba(
  width : Int32,
  height : Int32,
  channel : (Int32, Int32, Int32) -> Byte,
  metadata~ : Array[(Bytes, Bytes)] = [],
) -> Bytes {
  let scanlines = Bytes::makei((width * 4 + 1) * height, fn(i) {
    let stride = width * 4 + 1
    let x = i % stride
    if x == 0 {
      0
    } else {
      channel((x - 1) / 4, i / stride, (x - 1) % 4)
    }
  })
  fixture_png(
    [
      (
        b"IHDR",
        fixture_header(
          width.reinterpret_as_uint(),
          height.reinterpret_as_uint(),
          6,
        ),
      ),
      ..metadata,
      (b"IDAT", @zlib.compress(scanlines[:], strategy=Standard(level=0))),
      (b"IEND", b""),
    ],
  )
}

///|
fn palette_fixture(colors : Int32) -> Bytes {
  fixture_rgba(colors * 2 + 1, 7, fn(x, _, c) {
    let color = x % colors
    match c {
      0 => color.to_byte()
      1 => (color / 256).to_byte()
      2 => 17
      _ => (color * 13).to_byte()
    }
  })
}

///|
fn exact_palette(
  image : Decoded,
  order~ : PaletteOrder = Encounter,
) -> Encoding? {
  match collect_palette_stats(image) {
    Some(stats) => Some(build_palette_encoding(image, stats, order))
    None => None
  }
}

///|
fn assert_exact(input : Bytes, output : Bytes) -> Unit raise {
  let limits = Limits::default()
  let a = decode_png(input, limits)
  let b = decode_png(output, limits)
  assert_eq(a.header.width, b.header.width)
  assert_eq(a.header.height, b.header.height)
  for y in 0..<a.header.height {
    for x in 0..<a.header.width {
      assert_eq(a.rgba(x, y), b.rgba(x, y))
    }
  }
}

///|
test "valid/precise palette preserves hidden RGB and distinct alpha" {
  let input = fixture_rgba(253, 8, fn(x, _, c) {
    if c == 3 {
      (x % 3 * 100).to_byte()
    } else if x % 4 == 0 {
      7
    } else {
      18
    }
  })
  let result = optimize_png(input, Options::default())
  assert_exact(input, result.bytes)
  assert_true(result.report.output_bytes < input.length())
  assert_true(
    result.report.candidates.iter().any(fn(c) { c.representation == Indexed }),
  )
}

///|
test "edge/zero candidates returns the exact original and marks budget" {
  let input = palette_fixture(3)
  let result = optimize_png(input, { ..Options::default(), max_candidates: 0, })
  assert_eq(result.bytes, input)
  assert_eq(result.report.reason, BudgetExhausted)
  assert_true(result.report.search_incomplete)
}

///|
test "edge/first accepted candidate survives budget exhaustion" {
  let result = optimize_png(palette_fixture(3), {
    ..Options::default(),
    max_candidates: 1,
  })
  assert_eq(result.report.status, Optimized)
  assert_true(result.report.search_incomplete)
  assert_eq(result.report.candidates.length(), 1)
}

///|
test "edge/zero work does not generate a candidate" {
  let input = palette_fixture(1)
  let result = optimize_png(input, { ..Options::default(), max_work: 0L, })
  assert_eq(result.report.reason, BudgetExhausted)
  assert_eq(result.report.candidates.length(), 0)
  assert_eq(result.bytes, input)
}

///|
test "edge/unknown unsafe forces byte-identical fallback" {
  let input = fixture_rgba(64, 16, fn(_, _, _) { 255 }, metadata=[
    (b"vpAG", b"opaque"),
  ])
  let result = optimize_png(input, Options::default())
  assert_eq(result.report.reason, MetadataPolicy)
  assert_eq(result.bytes, input)
}

///|
test "valid/source palette dependency locks representation" {
  let input = fixture_rgba(64, 16, fn(_, _, _) { 255 }, metadata=[
    (b"PLTE", b"\xff\xff\xff"),
    (b"bKGD", b"\x00\xff\x00\xff\x00\xff"),
  ])
  let result = optimize_png(input, Options::default())
  assert_eq(result.report.status, Optimized)
  assert_false(
    result.report.candidates.iter().any(fn(c) { c.representation == Indexed }),
  )
  assert_exact(input, result.bytes)
}

///|
test "edge/truecolor background cannot overflow the 256 entry palette" {
  let input = fixture_rgba(256, 2, fn(x, _, _) { x.to_byte() }, metadata=[
    (b"bKGD", b"\x00\x01\x00\x02\x00\x03"),
  ])
  let result = optimize_png(input, Options::default())
  assert_true(
    result.report.candidates.iter().all(fn(c) { c.representation == Source }),
  )
  assert_exact(input, result.bytes)
}

///|
test "valid/png candidate order and results are deterministic" {
  let input = palette_fixture(17)
  let a = optimize_png(input, Options::default())
  let b = optimize_png(input, Options::default())
  assert_eq(a.bytes, b.bytes)
  assert_eq(a.report, b.report)
}

///|
fn assert_depth(colors : Int32, depth : Int32) -> Unit raise {
  let source = decode_png(palette_fixture(colors), Limits::default())
  match exact_palette(source) {
    Some(rep) => assert_eq(rep.depth, depth)
    None => fail("expected an exact palette")
  }
}

///|
test "valid/one color uses 1 bit" {
  assert_depth(1, 1)
}

///|
test "valid/two colors use 1 bit" {
  assert_depth(2, 1)
}

///|
test "valid/three colors use 2 bits" {
  assert_depth(3, 2)
}

///|
test "valid/four colors use 2 bits" {
  assert_depth(4, 2)
}

///|
test "valid/five colors use 4 bits" {
  assert_depth(5, 4)
}

///|
test "valid/sixteen colors use 4 bits" {
  assert_depth(16, 4)
}

///|
test "valid/seventeen colors use 8 bits" {
  assert_depth(17, 8)
}

///|
test "valid/two hundred fifty-six colors use 8 bits" {
  assert_depth(256, 8)
}

///|
test "edge/257 RGBA values skip palette" {
  let image = decode_png(palette_fixture(257), Limits::default())
  assert_true(exact_palette(image) is None)
}

///|
test "edge/palette fallback does not stop the source search" {
  let result = optimize_png(palette_fixture(257), Options::default())
  assert_eq(result.report.status, Optimized)
  assert_true(
    result.report.candidates.iter().all(fn(c) { c.representation == Source }),
  )
}

///|
fn assert_filter_roundtrip(filter : Filter, indexed : Bool) -> Unit raise {
  let input = palette_fixture(5)
  let original = decode_png(input, Limits::default())
  let encoding = if indexed {
    exact_palette(original).unwrap()
  } else {
    source_encoding(original)
  }
  let filtered = filter_rows(encoding, original.header.height, filter)
  let compressed = @zlib.compress(filtered[:])
  let size = candidate_size(original, encoding, compressed.length())
  let bytes = assemble(original, encoding, compressed, size)
  assert_eq(size, bytes.length())
  assert_true(candidate_matches(original, bytes, encoding, Limits::default()))
  assert_exact(input, bytes)
}

///|
test "valid/source filter none roundtrip" {
  assert_filter_roundtrip(NoneFilter, false)
}

///|
test "valid/source filter sub roundtrip" {
  assert_filter_roundtrip(Sub, false)
}

///|
test "valid/source filter up roundtrip" {
  assert_filter_roundtrip(Up, false)
}

///|
test "valid/source filter average roundtrip" {
  assert_filter_roundtrip(Average, false)
}

///|
test "valid/source filter paeth roundtrip" {
  assert_filter_roundtrip(Paeth, false)
}

///|
test "valid/source adaptive filter roundtrip" {
  assert_filter_roundtrip(Adaptive, false)
}

///|
test "valid/packed palette filter none roundtrip" {
  assert_filter_roundtrip(NoneFilter, true)
}

///|
test "valid/packed palette filter sub roundtrip" {
  assert_filter_roundtrip(Sub, true)
}

///|
test "valid/packed palette filter up roundtrip" {
  assert_filter_roundtrip(Up, true)
}

///|
test "valid/packed palette filter average roundtrip" {
  assert_filter_roundtrip(Average, true)
}

///|
test "valid/packed palette filter paeth roundtrip" {
  assert_filter_roundtrip(Paeth, true)
}

///|
test "valid/packed palette adaptive filter roundtrip" {
  assert_filter_roundtrip(Adaptive, true)
}

///|
test "valid/alpha-palette output uses no tRNS for an opaque source" {
  let input = fixture_rgba(19, 11, fn(x, _, c) {
    if c == 3 {
      255
    } else {
      (x % 3).to_byte()
    }
  })
  let original = decode_png(input, Limits::default())
  let palette = exact_palette(original).unwrap()
  assert_eq(palette.alpha, b"")
  assert_eq(palette.palette.length(), 9)
}

///|
test "edge/invalid layout references a missing palette entry" {
  let idat = @zlib.compress(b"\x00\x80"[:])
  let png = fixture_png([
    (b"IHDR", fixture_header(1, 1, 3, depth=1)),
    (b"PLTE", b"RGB"),
    (b"IDAT", idat),
    (b"IEND", b""),
  ])
  let result : Result[Decoded, PngError] = Ok(
    decode_png(png, Limits::default()),
  ) catch {
    e => Err(e)
  }
  assert_true(result is Err(InvalidPng(_)))
}

///|
test "edge/tiny already compact PNG falls back" {
  let input = fixture_rgb(b"\x00\x01\x02\x03")
  let result = optimize_png(input, Options::default())
  assert_eq(result.report.reason, NoSavings)
  assert_eq(result.bytes, input)
  assert_true(result.report.chosen is None)
}

///|
test "edge/invalid DEFLATE level is reported before search" {
  let result : Result[Outcome, PngError] = Ok(
    optimize_png(b"", { ..Options::default(), levels: [10], }),
  ) catch {
    e => Err(e)
  }
  assert_true(result is Err(InvalidOptions(_)))
}
