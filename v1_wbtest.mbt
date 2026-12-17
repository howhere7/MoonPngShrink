///|
fn fixture_gray(
  width : Int32,
  height : Int32,
  pixel : (Int32, Int32) -> Byte,
  metadata~ : Array[(Bytes, Bytes)] = [],
  after~ : Array[(Bytes, Bytes)] = [],
  level~ : Int32 = 0,
) -> Bytes {
  let stride = width + 1
  let scanlines = Bytes::makei(stride * height, fn(i) {
    let x = i % stride
    if x == 0 {
      0
    } else {
      pixel(x - 1, i / stride)
    }
  })
  fixture_png(
    [
      (
        b"IHDR",
        fixture_header(
          width.reinterpret_as_uint(),
          height.reinterpret_as_uint(),
          0,
        ),
      ),
      ..metadata,
      (b"IDAT", @zlib.compress(scanlines[:], strategy=Standard(level~))),
      ..after,
      (b"IEND", b""),
    ],
  )
}

///|
fn fixture_gray_alpha(
  width : Int32,
  height : Int32,
  pixel : (Int32, Int32) -> (Byte, Byte),
  metadata~ : Array[(Bytes, Bytes)] = [],
  after~ : Array[(Bytes, Bytes)] = [],
  level~ : Int32 = 0,
) -> Bytes {
  let stride = width * 2 + 1
  let scanlines = Bytes::makei(stride * height, fn(i) {
    let col = i % stride
    if col == 0 {
      0
    } else {
      let (g, a) = pixel((col - 1) / 2, i / stride)
      if (col - 1) % 2 == 0 {
        g
      } else {
        a
      }
    }
  })
  fixture_png(
    [
      (
        b"IHDR",
        fixture_header(
          width.reinterpret_as_uint(),
          height.reinterpret_as_uint(),
          4,
        ),
      ),
      ..metadata,
      (b"IDAT", @zlib.compress(scanlines[:], strategy=Standard(level~))),
      ..after,
      (b"IEND", b""),
    ],
  )
}

///|
fn fixture_indexed(
  width : Int32,
  height : Int32,
  depth : Int32,
  palette : Bytes,
  pixel : (Int32, Int32) -> Int32,
  before_plte~ : Array[(Bytes, Bytes)] = [],
  after_plte~ : Array[(Bytes, Bytes)] = [],
  after_idat~ : Array[(Bytes, Bytes)] = [],
  level~ : Int32 = 0,
) -> Bytes {
  let row_bytes = (width * depth + 7) / 8
  let scanlines = FixedArray::make((row_bytes + 1) * height, b'\x00')
  for y in 0..<height {
    let row_offset = y * (row_bytes + 1)
    scanlines[row_offset] = b'\x00'
    for x in 0..<width {
      let idx = pixel(x, y)
      let bit = x * depth
      let pos = row_offset + 1 + bit / 8
      scanlines[pos] = (scanlines[pos].to_int() | (idx << (8 - depth - bit % 8))).to_byte()
    }
  }
  let raw = Bytes::makei(scanlines.length(), fn(i) { scanlines[i] })
  fixture_png(
    [
      (
        b"IHDR",
        fixture_header(
          width.reinterpret_as_uint(),
          height.reinterpret_as_uint(),
          3,
          depth=depth.to_byte(),
        ),
      ),
      ..before_plte,
      (b"PLTE", palette),
      ..after_plte,
      (b"IDAT", @zlib.compress(raw[:], strategy=Standard(level~))),
      ..after_idat,
      (b"IEND", b""),
    ],
  )
}

///|
fn assert_filter_roundtrip_bytes(input : Bytes, filter : Filter) -> Unit raise {
  let original = decode_png(input, Limits::default())
  let encoding = source_encoding(original)
  let filtered = filter_rows(encoding, original.header.height, filter)
  let compressed = @zlib.compress(filtered[:])
  let size = candidate_size(original, encoding, compressed.length())
  let bytes = assemble(original, encoding, compressed, size)
  assert_eq(size, bytes.length())
  assert_true(candidate_matches(original, bytes, encoding, Limits::default()))
  assert_exact(input, bytes)
}

///|
test "valid/gray8 decodes opaque grayscale samples" {
  let input = fixture_gray(3, 2, fn(x, y) {
    ((x * 40 + y * 10) & 255).to_byte()
  })
  let decoded = decode_png(input, Limits::default())
  assert_eq(decoded.header.color, 0)
  assert_eq(decoded.rgba(0, 0), 0x000000FFU)
  assert_eq(decoded.rgba(1, 0), 0x282828FFU)
  assert_eq(decoded.rgba(2, 1), 0x5A5A5AFFU)
}

///|
test "valid/gray8 with tRNS preserves hidden gray under zero alpha" {
  let input = fixture_gray(
    16,
    8,
    fn(x, _) { if x % 2 == 0 { b'\x2A' } else { b'\x90' } },
    metadata=[(b"tRNS", b"\x00\x2A")],
  )
  let decoded = decode_png(input, Limits::default())
  assert_eq(decoded.rgba(0, 0), 0x2A2A2A00U)
  assert_eq(decoded.rgba(1, 0), 0x909090FFU)
  let result = optimize_png(input, Options::default())
  assert_exact(input, result.bytes)
  assert_eq(result.report.status, Optimized)
}

///|
test "valid/gray8 optimizes 256-shade gradient losslessly" {
  let input = fixture_gray(256, 4, fn(x, y) { ((x + y) & 255).to_byte() })
  let result = optimize_png(input, Options::default())
  assert_exact(input, result.bytes)
  assert_eq(result.report.status, Optimized)
  assert_true(result.bytes.length() < input.length())
}

///|
test "edge/gray ICC profiles cannot be copied to RGB palettes" {
  let profile = b"Gray\x00\x00\x78\x9c\x03\x00\x00\x00\x00\x01"
  let metadata = [(b"iCCP", profile)]
  let gray = fixture_gray(64, 16, fn(x, _) { (x % 2).to_byte() }, metadata~)
  let la = fixture_gray_alpha(64, 16, fn(_, _) { (17, 128) }, metadata~)
  for input in [gray, la] {
    let result = optimize_png(input, Options::default())
    assert_true(
      result.report.candidates.iter().all(fn(c) { c.representation == Source }),
    )
    let out = decode_png(result.bytes, Limits::default())
    assert_eq(
      find_chunk(out.before, b"iCCP").unwrap().payload.to_owned(),
      profile,
    )
    assert_exact(input, result.bytes)
  }
}

///|
test "valid/gray8 with sBIT maps 1-byte sBIT to 3-byte indexed sBIT" {
  let input = fixture_gray(
    64,
    16,
    fn(x, _) { if x % 2 == 0 { b'\x10' } else { b'\xE0' } },
    metadata=[(b"sBIT", b"\x06")],
  )
  let original = decode_png(input, Limits::default())
  let enc = exact_palette(original).unwrap()
  assert_eq(enc.remapped_sbit, Some(b"\x06\x06\x06"))
  let result = optimize_png(input, Options::default())
  assert_exact(input, result.bytes)
  let out = decode_png(result.bytes, Limits::default())
  let sbit = find_chunk(out.before, b"sBIT").unwrap()
  if out.header.color == 3 {
    assert_eq(sbit.payload.to_owned(), b"\x06\x06\x06")
  } else {
    assert_eq(sbit.payload.to_owned(), b"\x06")
  }
}

///|
test "valid/gray8 with bKGD keeps source representation and bKGD chunk" {
  let input = fixture_gray(64, 16, fn(x, _) { (x % 3 * 50).to_byte() }, metadata=[
    (b"bKGD", b"\x00\x32"),
  ])
  let result = optimize_png(input, Options::default())
  assert_eq(result.report.status, Optimized)
  assert_false(
    result.report.candidates.iter().any(fn(c) { c.representation == Indexed }),
  )
  assert_exact(input, result.bytes)
  let out = decode_png(result.bytes, Limits::default())
  assert_eq(
    find_chunk(out.before, b"bKGD").unwrap().payload.to_owned(),
    b"\x00\x32",
  )
}

///|
test "valid/gray8 filter none roundtrip" {
  assert_filter_roundtrip_bytes(
    fixture_gray(23, 7, fn(x, y) { ((x * 17 + y * 31) & 255).to_byte() }),
    NoneFilter,
  )
}

///|
test "valid/gray8 filter sub roundtrip" {
  assert_filter_roundtrip_bytes(
    fixture_gray(23, 7, fn(x, y) { ((x * 17 + y * 31) & 255).to_byte() }),
    Sub,
  )
}

///|
test "valid/gray8 filter up roundtrip" {
  assert_filter_roundtrip_bytes(
    fixture_gray(23, 7, fn(x, y) { ((x * 17 + y * 31) & 255).to_byte() }),
    Up,
  )
}

///|
test "valid/gray8 filter average roundtrip" {
  assert_filter_roundtrip_bytes(
    fixture_gray(23, 7, fn(x, y) { ((x * 17 + y * 31) & 255).to_byte() }),
    Average,
  )
}

///|
test "valid/gray8 filter paeth roundtrip" {
  assert_filter_roundtrip_bytes(
    fixture_gray(23, 7, fn(x, y) { ((x * 17 + y * 31) & 255).to_byte() }),
    Paeth,
  )
}

///|
test "valid/gray8 filter adaptive roundtrip" {
  assert_filter_roundtrip_bytes(
    fixture_gray(23, 7, fn(x, y) { ((x * 17 + y * 31) & 255).to_byte() }),
    Adaptive,
  )
}

///|
test "valid/gray-alpha decodes straight gray and alpha" {
  let input = fixture_gray_alpha(4, 2, fn(x, y) {
    ((x * 50 + 10).to_byte(), (y * 120).to_byte())
  })
  let decoded = decode_png(input, Limits::default())
  assert_eq(decoded.header.color, 4)
  assert_eq(decoded.rgba(0, 0), 0x0A0A0A00U)
  assert_eq(decoded.rgba(1, 1), 0x3C3C3C78U)
}

///|
test "valid/gray-alpha same gray different alpha converts to indexed" {
  let input = fixture_gray_alpha(120, 12, fn(x, _) {
    (b'\x44', (x % 4 * 85).to_byte())
  })
  let result = optimize_png(input, Options::default())
  assert_exact(input, result.bytes)
  assert_eq(result.report.status, Optimized)
  assert_true(
    result.report.candidates.iter().any(fn(c) { c.representation == Indexed }),
  )
}

///|
test "valid/gray-alpha over 256 pairs skips palette and optimizes source" {
  let input = fixture_gray_alpha(257, 4, fn(x, _) {
    ((x % 64).to_byte(), (x / 64 * 50).to_byte())
  })
  let result = optimize_png(input, Options::default())
  assert_exact(input, result.bytes)
  assert_eq(result.report.status, Optimized)
  assert_true(
    result.report.candidates.iter().all(fn(c) { c.representation == Source }),
  )
}

///|
test "valid/gray-alpha with sBIT locks source representation" {
  let input = fixture_gray_alpha(
    48,
    8,
    fn(x, _) { ((x % 2 * 200).to_byte(), b'\x80') },
    metadata=[(b"sBIT", b"\x08\x04")],
  )
  let result = optimize_png(input, Options::default())
  assert_exact(input, result.bytes)
  assert_true(
    result.report.candidates.iter().all(fn(c) { c.representation == Source }),
  )
}

///|
test "valid/gray-alpha with bKGD locks source representation" {
  let input = fixture_gray_alpha(
    48,
    8,
    fn(x, _) { ((x % 2 * 200).to_byte(), b'\xFF') },
    metadata=[(b"bKGD", b"\x00\xC8")],
  )
  let result = optimize_png(input, Options::default())
  assert_exact(input, result.bytes)
  assert_true(
    result.report.candidates.iter().all(fn(c) { c.representation == Source }),
  )
}

///|
test "valid/gray-alpha filter none roundtrip" {
  assert_filter_roundtrip_bytes(
    fixture_gray_alpha(19, 5, fn(x, y) {
      (((x * 13 + y * 7) & 255).to_byte(), ((x * 29) & 255).to_byte())
    }),
    NoneFilter,
  )
}

///|
test "valid/gray-alpha filter sub roundtrip" {
  assert_filter_roundtrip_bytes(
    fixture_gray_alpha(19, 5, fn(x, y) {
      (((x * 13 + y * 7) & 255).to_byte(), ((x * 29) & 255).to_byte())
    }),
    Sub,
  )
}

///|
test "valid/gray-alpha filter up roundtrip" {
  assert_filter_roundtrip_bytes(
    fixture_gray_alpha(19, 5, fn(x, y) {
      (((x * 13 + y * 7) & 255).to_byte(), ((x * 29) & 255).to_byte())
    }),
    Up,
  )
}

///|
test "valid/gray-alpha filter average roundtrip" {
  assert_filter_roundtrip_bytes(
    fixture_gray_alpha(19, 5, fn(x, y) {
      (((x * 13 + y * 7) & 255).to_byte(), ((x * 29) & 255).to_byte())
    }),
    Average,
  )
}

///|
test "valid/gray-alpha filter paeth roundtrip" {
  assert_filter_roundtrip_bytes(
    fixture_gray_alpha(19, 5, fn(x, y) {
      (((x * 13 + y * 7) & 255).to_byte(), ((x * 29) & 255).to_byte())
    }),
    Paeth,
  )
}

///|
test "valid/gray-alpha filter adaptive roundtrip" {
  assert_filter_roundtrip_bytes(
    fixture_gray_alpha(19, 5, fn(x, y) {
      (((x * 13 + y * 7) & 255).to_byte(), ((x * 29) & 255).to_byte())
    }),
    Adaptive,
  )
}

///|
test "valid/indexed 1-bit odd width decodes and optimizes" {
  let input = fixture_indexed(13, 9, 1, b"\x10\x20\x30\xE0\xD0\xC0", fn(x, y) {
    (x + y) % 2
  })
  let decoded = decode_png(input, Limits::default())
  assert_eq(decoded.header.depth, 1)
  assert_eq(decoded.rgba(0, 0), 0x102030FFU)
  assert_eq(decoded.rgba(1, 0), 0xE0D0C0FFU)
  let result = optimize_png(input, Options::default())
  assert_exact(input, result.bytes)
}

///|
test "valid/indexed 2-bit odd width decodes and optimizes" {
  let input = fixture_indexed(
    11,
    7,
    2,
    b"\x01\x02\x03\x11\x12\x13\x21\x22\x23\x31\x32\x33",
    fn(x, y) { (x + y) % 4 },
  )
  let decoded = decode_png(input, Limits::default())
  assert_eq(decoded.header.depth, 2)
  assert_eq(decoded.rgba(3, 0), 0x313233FFU)
  let result = optimize_png(input, Options::default())
  assert_exact(input, result.bytes)
}

///|
test "valid/indexed 4-bit odd width decodes and optimizes" {
  let pal = Bytes::makei(15, fn(i) { (i * 15).to_byte() })
  let input = fixture_indexed(15, 7, 4, pal, fn(x, y) { (x + y) % 5 })
  let decoded = decode_png(input, Limits::default())
  assert_eq(decoded.header.depth, 4)
  let result = optimize_png(input, Options::default())
  assert_exact(input, result.bytes)
}

///|
test "valid/indexed removes unused palette entries and shrinks 8-bit to 1-bit" {
  // 20-entry 8-bit palette where only entries 5 and 17 are used.
  let pal = Bytes::makei(60, fn(i) { (i * 4).to_byte() })
  let input = fixture_indexed(64, 16, 8, pal, fn(x, _) {
    if x % 2 == 0 {
      5
    } else {
      17
    }
  })
  let result = optimize_png(input, Options::default())
  assert_exact(input, result.bytes)
  assert_eq(result.report.status, Optimized)
  let out = decode_png(result.bytes, Limits::default())
  assert_eq(out.header.color, 3)
  assert_eq(out.header.depth, 1)
  assert_eq(out.palette.length(), 6)
}

///|
test "valid/indexed deduplicates identical RGBA palette entries and shrinks depth" {
  // 8 entries that are all duplicates of 2 unique colors.
  let pal = b"\xAA\xBB\xCC\xAA\xBB\xCC\x11\x22\x33\x11\x22\x33\xAA\xBB\xCC\x11\x22\x33\xAA\xBB\xCC\x11\x22\x33"
  let input = fixture_indexed(64, 16, 4, pal, fn(x, _) { x % 8 })
  let result = optimize_png(input, Options::default())
  assert_exact(input, result.bytes)
  let out = decode_png(result.bytes, Limits::default())
  assert_eq(out.header.depth, 1)
  assert_eq(out.palette.length(), 6)
}

///|
test "valid/indexed does not merge same RGB with different alpha" {
  let pal = b"\xAA\xBB\xCC\xAA\xBB\xCC\xAA\xBB\xCC"
  let input = fixture_indexed(60, 12, 8, pal, fn(x, _) { x % 3 }, after_plte=[
    (b"tRNS", b"\x00\x80\xFF"),
  ])
  let result = optimize_png(input, Options::default())
  assert_exact(input, result.bytes)
  let out = decode_png(result.bytes, Limits::default())
  assert_eq(out.header.depth, 2)
  assert_eq(out.palette.length(), 9)
  // Trailing opaque 0xFF in tRNS should be trimmed when AlphaFrequency puts transparent entries first.
  assert_eq(out.transparency.length(), 2)
}

///|
test "valid/indexed trims all-opaque tRNS chunk completely" {
  let pal = b"\x10\x20\x30\x40\x50\x60\x70\x80\x90"
  let input = fixture_indexed(48, 12, 8, pal, fn(x, _) { x % 2 }, after_plte=[
    (b"tRNS", b"\xFF\xFF\xFF"),
  ])
  let result = optimize_png(input, Options::default())
  assert_exact(input, result.bytes)
  let out = decode_png(result.bytes, Limits::default())
  assert_eq(out.transparency.length(), 0)
  assert_eq(out.header.depth, 1)
}

///|
test "valid/indexed shrinks 8-bit to 4-bit" {
  let pal = Bytes::makei(300, fn(i) { ((i * 7) & 255).to_byte() })
  let input = fixture_indexed(64, 16, 8, pal, fn(x, _) { x % 12 })
  let result = optimize_png(input, Options::default())
  assert_exact(input, result.bytes)
  let out = decode_png(result.bytes, Limits::default())
  assert_eq(out.header.depth, 4)
  assert_eq(out.palette.length(), 36)
}

///|
test "valid/indexed shrinks 8-bit to 2-bit" {
  let pal = Bytes::makei(120, fn(i) { ((i * 11) & 255).to_byte() })
  let input = fixture_indexed(64, 16, 8, pal, fn(x, _) { x % 4 })
  let result = optimize_png(input, Options::default())
  assert_exact(input, result.bytes)
  let out = decode_png(result.bytes, Limits::default())
  assert_eq(out.header.depth, 2)
  assert_eq(out.palette.length(), 12)
}

///|
test "valid/indexed shrinks 4-bit to 2-bit" {
  let pal = Bytes::makei(48, fn(i) { ((i * 9) & 255).to_byte() })
  let input = fixture_indexed(64, 16, 4, pal, fn(x, _) { 10 + x % 3 })
  let result = optimize_png(input, Options::default())
  assert_exact(input, result.bytes)
  let out = decode_png(result.bytes, Limits::default())
  assert_eq(out.header.depth, 2)
  assert_eq(out.palette.length(), 9)
}

///|
test "valid/indexed shrinks 2-bit to 1-bit" {
  let pal = b"\x01\x02\x03\x11\x12\x13\x21\x22\x23\x31\x32\x33"
  let input = fixture_indexed(64, 16, 2, pal, fn(x, _) {
    if x % 2 == 0 {
      2
    } else {
      3
    }
  })
  let result = optimize_png(input, Options::default())
  assert_exact(input, result.bytes)
  let out = decode_png(result.bytes, Limits::default())
  assert_eq(out.header.depth, 1)
  assert_eq(out.palette.length(), 6)
}

///|
test "valid/indexed remaps bKGD when palette shrinks and reorders" {
  let pal = b"\x01\x01\x01\x02\x02\x02\x03\x03\x03\x04\x04\x04\x05\x05\x05\x06\x06\x06"
  // Pixels only use indices 3 and 5; bKGD points to index 5.
  let input = fixture_indexed(
    64,
    16,
    8,
    pal,
    fn(x, _) { if x % 2 == 0 { 3 } else { 5 } },
    after_plte=[(b"bKGD", b"\x05")],
  )
  let result = optimize_png(input, Options::default())
  assert_exact(input, result.bytes)
  let out = decode_png(result.bytes, Limits::default())
  assert_eq(out.header.depth, 1)
  let bkgd = find_chunk(out.before, b"bKGD").unwrap()
  assert_eq(out.palette_rgba(bkgd.payload[0].to_int()), 0x060606FFU)
}

///|
test "valid/indexed preserves unused bKGD color entry when remapping" {
  let pal = b"\x10\x10\x10\x20\x20\x20\x30\x30\x30\x40\x40\x40\x50\x50\x50"
  // Pixels only use index 1; bKGD points to unused index 4.
  let input = fixture_indexed(64, 16, 8, pal, fn(_, _) { 1 }, after_plte=[
    (b"bKGD", b"\x04"),
  ])
  let result = optimize_png(input, Options::default())
  assert_exact(input, result.bytes)
  let out = decode_png(result.bytes, Limits::default())
  assert_eq(out.header.depth, 1)
  assert_eq(out.palette.length(), 6)
  let bkgd = find_chunk(out.before, b"bKGD").unwrap()
  assert_eq(out.palette_rgba(bkgd.payload[0].to_int()), 0x505050FFU)
}

///|
test "valid/indexed remaps and merges hIST weights across duplicate colors" {
  // Entries 0 and 2 have identical RGB (0x10, 0x20, 0x30); entry 1 is unused with 0 hist;
  // entry 3 is (0xAA, 0xBB, 0xCC).
  let pal = b"\x10\x20\x30\x99\x99\x99\x10\x20\x30\xAA\xBB\xCC"
  let hist = b"\x00\x0A\x00\x00\x00\x14\x00\x05"
  let input = fixture_indexed(
    64,
    16,
    8,
    pal,
    fn(x, _) { if x % 3 == 0 { 0 } else if x % 3 == 1 { 2 } else { 3 } },
    after_plte=[(b"hIST", hist)],
  )
  let result = optimize_png(input, Options::default())
  assert_exact(input, result.bytes)
  let out = decode_png(result.bytes, Limits::default())
  assert_eq(out.header.depth, 1)
  let out_hist = find_chunk(out.before, b"hIST").unwrap()
  assert_eq(out_hist.payload.length(), 4)
  let orig_map = hist_by_rgba(
    decode_png(input, Limits::default()),
    find_chunk(decode_png(input, Limits::default()).before, b"hIST").unwrap(),
  )
  let out_map = hist_by_rgba(out, out_hist)
  assert_eq(orig_map, out_map)
  assert_eq(out_map[0x102030FFU], 30)
  assert_eq(out_map[0xAABBCCFFU], 5)
}

///|
test "edge/indexed hIST merge overflow keeps source palette safely" {
  // Two identical entries whose hIST sum exceeds 65535 (50000 + 50000).
  let pal = b"\x10\x20\x30\x10\x20\x30\xAA\xBB\xCC"
  let hist = b"\xC3\x50\xC3\x50\x00\x01"
  let input = fixture_indexed(64, 16, 8, pal, fn(x, _) { x % 3 }, after_plte=[
    (b"hIST", hist),
  ])
  let result = optimize_png(input, Options::default())
  assert_exact(input, result.bytes)
  assert_true(
    result.report.candidates.iter().all(fn(c) { c.representation == Source }),
  )
}

///|
test "valid/indexed preserves sBIT, gAMA, pHYs and tEXt during re-optimization" {
  let pal = b"\x10\x20\x30\x40\x50\x60\x70\x80\x90\xA0\xB0\xC0"
  let input = fixture_indexed(
    64,
    16,
    8,
    pal,
    fn(x, _) { if x % 2 == 0 { 0 } else { 3 } },
    before_plte=[(b"gAMA", b"\x00\x00\xB1\x8F"), (b"sBIT", b"\x08\x08\x08")],
    after_plte=[(b"pHYs", b"\x00\x00\x0B\x13\x00\x00\x0B\x13\x01")],
    after_idat=[(b"tEXt", b"Author\x00MoonPngShrink")],
  )
  let result = optimize_png(input, Options::default())
  assert_exact(input, result.bytes)
  let out = decode_png(result.bytes, Limits::default())
  assert_eq(out.header.depth, 1)
  assert_eq(
    find_chunk(out.before, b"gAMA").unwrap().payload.to_owned(),
    b"\x00\x00\xB1\x8F",
  )
  assert_eq(
    find_chunk(out.before, b"sBIT").unwrap().payload.to_owned(),
    b"\x08\x08\x08",
  )
  assert_eq(
    find_chunk(out.before, b"pHYs").unwrap().payload.to_owned(),
    b"\x00\x00\x0B\x13\x00\x00\x0B\x13\x01",
  )
  assert_eq(
    find_chunk(out.after, b"tEXt").unwrap().payload.to_owned(),
    b"Author\x00MoonPngShrink",
  )
}

///|
test "valid/palette ordering AlphaFrequency puts transparent entries first" {
  let input = fixture_rgba(40, 10, fn(x, _, c) {
    match x % 4 {
      0 => if c == 3 { 255 } else { 10 }
      1 => if c == 3 { 255 } else { 20 }
      2 => if c == 3 { 255 } else { 30 }
      _ => if c == 3 { 50 } else { 40 }
    }
  })
  let image = decode_png(input, Limits::default())
  let enc_encounter = exact_palette(image, order=Encounter).unwrap()
  let enc_alpha_freq = exact_palette(image, order=AlphaFrequency).unwrap()
  assert_eq(enc_encounter.alpha.length(), 4)
  assert_eq(enc_alpha_freq.alpha.length(), 1)
  assert_eq(enc_alpha_freq.alpha[0], b'\x32')
}

///|
test "valid/palette ordering Luminance produces exact pixels" {
  let input = palette_fixture(12)
  let image = decode_png(input, Limits::default())
  let enc = exact_palette(image, order=Luminance).unwrap()
  assert_eq(enc.palette_order, Some(Luminance))
  let filtered = filter_rows(enc, image.header.height, Adaptive)
  let compressed = @zlib.compress(filtered[:])
  let size = candidate_size(image, enc, compressed.length())
  let bytes = assemble(image, enc, compressed, size)
  assert_true(candidate_matches(image, bytes, enc, Limits::default()))
  assert_exact(input, bytes)
}

///|
test "valid/fast default and deep presets all produce valid deterministic results" {
  let input = palette_fixture(10)
  let fast = optimize_png(input, Options::fast())
  let def = optimize_png(input, Options::default())
  let deep = optimize_png(input, Options::deep())
  assert_exact(input, fast.bytes)
  assert_exact(input, def.bytes)
  assert_exact(input, deep.bytes)
  assert_eq(fast.report.schema_version, 2)
  assert_true(fast.report.candidates.length() <= Options::fast().max_candidates)
  assert_true(
    def.report.candidates.length() <= Options::default().max_candidates,
  )
  assert_true(deep.report.candidates.length() <= Options::deep().max_candidates)
  assert_true(deep.bytes.length() <= fast.bytes.length())
}

///|
test "valid/deep preset evaluates multiple palette orders on multi-color RGBA" {
  let input = fixture_rgba(64, 16, fn(x, y, c) {
    let id = (x / 2 + y) % 12
    match c {
      0 => (id * 20).to_byte()
      1 => ((12 - id) * 18).to_byte()
      2 => ((id * 37) & 255).to_byte()
      _ => if id % 3 == 0 { 128 } else { 255 }
    }
  })
  let result = optimize_png(input, Options::deep())
  assert_exact(input, result.bytes)
  let orders : Array[PaletteOrder] = []
  for c in result.report.candidates {
    if c.palette_order is Some(o) && !orders.contains(o) {
      orders.push(o)
    }
  }
  assert_true(orders.length() >= 2)
}

///|
test "valid/duplicate palette layouts are deduplicated to save budget" {
  // Single color image: AlphaFrequency, Luminance, Encounter all yield identical palette.
  let input = fixture_rgba(32, 8, fn(_, _, c) {
    match c {
      0 => 10
      1 => 20
      2 => 30
      _ => 255
    }
  })
  let result = optimize_png(input, { ..Options::deep(), levels: [6], })
  let indexed_count = result.report.candidates
    .iter()
    .filter(fn(c) { c.representation == Indexed })
    .count()
  // Only 1 unique palette encoding * 6 filters = 6 indexed candidates.
  assert_eq(indexed_count, 6)
}

///|
test "invalid/gray8 forbids PLTE chunk" {
  let input = fixture_gray(1, 1, fn(_, _) { 0 }, metadata=[
    (b"PLTE", b"\x00\x00\x00"),
  ])
  input_error(input, InvalidPng(""))
}

///|
test "invalid/gray-alpha forbids PLTE chunk" {
  let input = fixture_gray_alpha(1, 1, fn(_, _) { (0, 255) }, metadata=[
    (b"PLTE", b"\x00\x00\x00"),
  ])
  input_error(input, InvalidPng(""))
}

///|
test "invalid/gray-alpha forbids tRNS chunk" {
  let input = fixture_gray_alpha(1, 1, fn(_, _) { (0, 255) }, metadata=[
    (b"tRNS", b"\x00\x00"),
  ])
  input_error(input, InvalidPng(""))
}

///|
test "invalid/gray8 tRNS wrong length" {
  let input = fixture_gray(1, 1, fn(_, _) { 0 }, metadata=[(b"tRNS", b"\x00")])
  input_error(input, InvalidPng(""))
}

///|
test "invalid/gray8 tRNS nonzero high byte" {
  let input = fixture_gray(1, 1, fn(_, _) { 0 }, metadata=[
    (b"tRNS", b"\x01\x00"),
  ])
  input_error(input, InvalidPng(""))
}

///|
test "invalid/gray8 bKGD wrong length" {
  let input = fixture_gray(1, 1, fn(_, _) { 0 }, metadata=[
    (b"bKGD", b"\x00\x00\x00\x00\x00\x00"),
  ])
  input_error(input, InvalidPng(""))
}

///|
test "invalid/gray8 bKGD nonzero high byte" {
  let input = fixture_gray(1, 1, fn(_, _) { 0 }, metadata=[
    (b"bKGD", b"\x01\x05"),
  ])
  input_error(input, InvalidPng(""))
}

///|
test "invalid/gray8 sBIT wrong length" {
  let input = fixture_gray(1, 1, fn(_, _) { 0 }, metadata=[
    (b"sBIT", b"\x08\x08"),
  ])
  input_error(input, InvalidPng(""))
}

///|
test "invalid/gray8 sBIT zero value" {
  let input = fixture_gray(1, 1, fn(_, _) { 0 }, metadata=[(b"sBIT", b"\x00")])
  input_error(input, InvalidPng(""))
}

///|
test "invalid/gray8 sBIT above 8" {
  let input = fixture_gray(1, 1, fn(_, _) { 0 }, metadata=[(b"sBIT", b"\x09")])
  input_error(input, InvalidPng(""))
}

///|
test "invalid/gray-alpha sBIT wrong length" {
  let input = fixture_gray_alpha(1, 1, fn(_, _) { (0, 255) }, metadata=[
    (b"sBIT", b"\x08"),
  ])
  input_error(input, InvalidPng(""))
}

///|
test "invalid/gray-alpha bKGD wrong length" {
  let input = fixture_gray_alpha(1, 1, fn(_, _) { (0, 255) }, metadata=[
    (b"bKGD", b"\x00"),
  ])
  input_error(input, InvalidPng(""))
}

///|
test "invalid/indexed missing PLTE" {
  let png = fixture_png([
    (b"IHDR", fixture_header(1, 1, 3, depth=8)),
    (b"IDAT", @zlib.compress(b"\x00\x00"[:])),
    (b"IEND", b""),
  ])
  input_error(png, InvalidPng(""))
}

///|
test "invalid/indexed PLTE exceeds 1-bit depth capacity" {
  let png = fixture_indexed(1, 1, 1, b"\x00\x00\x00\x11\x11\x11\x22\x22\x22", fn(
    _,
    _,
  ) {
    0
  })
  input_error(png, InvalidPng(""))
}

///|
test "invalid/indexed PLTE exceeds 2-bit depth capacity" {
  let pal = Bytes::makei(15, fn(i) { i.to_byte() })
  let png = fixture_indexed(1, 1, 2, pal, fn(_, _) { 0 })
  input_error(png, InvalidPng(""))
}

///|
test "invalid/indexed PLTE not divisible by 3" {
  let png = fixture_indexed(1, 1, 8, b"\x01\x02\x03\x04", fn(_, _) { 0 })
  input_error(png, InvalidPng(""))
}

///|
test "invalid/indexed tRNS longer than PLTE" {
  let png = fixture_indexed(1, 1, 8, b"\x01\x02\x03", fn(_, _) { 0 }, after_plte=[
    (b"tRNS", b"\x00\xFF"),
  ])
  input_error(png, InvalidPng(""))
}

///|
test "invalid/indexed tRNS empty" {
  let png = fixture_indexed(1, 1, 8, b"\x01\x02\x03", fn(_, _) { 0 }, after_plte=[
    (b"tRNS", b""),
  ])
  input_error(png, InvalidPng(""))
}

///|
test "invalid/indexed bKGD before PLTE" {
  let png = fixture_indexed(1, 1, 8, b"\x01\x02\x03", fn(_, _) { 0 }, before_plte=[
    (b"bKGD", b"\x00"),
  ])
  input_error(png, InvalidPng(""))
}

///|
test "invalid/indexed bKGD out of palette range" {
  let png = fixture_indexed(1, 1, 8, b"\x01\x02\x03", fn(_, _) { 0 }, after_plte=[
    (b"bKGD", b"\x01"),
  ])
  input_error(png, InvalidPng(""))
}

///|
test "invalid/indexed hIST wrong length" {
  let png = fixture_indexed(
    1,
    1,
    8,
    b"\x01\x02\x03\x04\x05\x06",
    fn(_, _) { 0 },
    after_plte=[(b"hIST", b"\x00\x01")],
  )
  input_error(png, InvalidPng(""))
}

///|
test "invalid/indexed sBIT wrong length" {
  let png = fixture_indexed(1, 1, 8, b"\x01\x02\x03", fn(_, _) { 0 }, before_plte=[
    (b"sBIT", b"\x08\x08"),
  ])
  input_error(png, InvalidPng(""))
}

///|
test "invalid/indexed 4-bit pixel index out of range" {
  let idat = @zlib.compress(b"\x00\x30"[:])
  let png = fixture_png([
    (b"IHDR", fixture_header(1, 1, 3, depth=4)),
    (b"PLTE", b"\x01\x02\x03\x04\x05\x06"),
    (b"IDAT", idat),
    (b"IEND", b""),
  ])
  input_error(png, InvalidPng(""))
}

///|
test "invalid/indexed 8-bit pixel index out of range" {
  let idat = @zlib.compress(b"\x00\x05"[:])
  let png = fixture_png([
    (b"IHDR", fixture_header(1, 1, 3, depth=8)),
    (b"PLTE", b"\x01\x02\x03\x04\x05\x06"),
    (b"IDAT", idat),
    (b"IEND", b""),
  ])
  input_error(png, InvalidPng(""))
}

///|
test "edge/grayscale 1-bit unsupported" {
  input_error(fixture_dimensions(1, 1, color=0, depth=1), UnsupportedPng(""))
}

///|
test "edge/grayscale 2-bit unsupported" {
  input_error(fixture_dimensions(1, 1, color=0, depth=2), UnsupportedPng(""))
}

///|
test "edge/RGBA 16-bit unsupported" {
  input_error(fixture_dimensions(1, 1, color=6, depth=16), UnsupportedPng(""))
}

///|
test "edge/options reject max_candidates above 256" {
  let result : Result[Outcome, PngError] = Ok(
    optimize_png(b"", { ..Options::default(), max_candidates: 257, }),
  ) catch {
    e => Err(e)
  }
  assert_true(result is Err(InvalidOptions(_)))
}

///|
test "edge/options reject negative max_work" {
  let result : Result[Outcome, PngError] = Ok(
    optimize_png(b"", { ..Options::default(), max_work: -1L, }),
  ) catch {
    e => Err(e)
  }
  assert_true(result is Err(InvalidOptions(_)))
}

///|
test "edge/options reject empty levels" {
  let result : Result[Outcome, PngError] = Ok(
    optimize_png(b"", { ..Options::default(), levels: [], }),
  ) catch {
    e => Err(e)
  }
  assert_true(result is Err(InvalidOptions(_)))
}

///|
test "edge/options reject too many palette orders" {
  let result : Result[Outcome, PngError] = Ok(
    optimize_png(b"", {
      ..Options::default(),
      palette_orders: [Encounter, AlphaFrequency, Luminance, Encounter],
    }),
  ) catch {
    e => Err(e)
  }
  assert_true(result is Err(InvalidOptions(_)))
}

///|
test "edge/options reject invalid limits" {
  let result : Result[Outcome, PngError] = Ok(
    optimize_png(b"", {
      ..Options::default(),
      limits: { ..Limits::default(), max_chunks: 2, },
    }),
  ) catch {
    e => Err(e)
  }
  assert_true(result is Err(InvalidOptions(_)))
}

///|
test "valid/no_palette disables indexed rewrite on indexed input too" {
  let pal = b"\x10\x20\x30\x40\x50\x60\x70\x80\x90\xA0\xB0\xC0"
  let input = fixture_indexed(64, 16, 8, pal, fn(x, _) { x % 2 })
  let result = optimize_png(input, {
    ..Options::default(),
    allow_palette: false,
  })
  assert_exact(input, result.bytes)
  assert_true(
    result.report.candidates.iter().all(fn(c) { c.representation == Source }),
  )
  let out = decode_png(result.bytes, Limits::default())
  assert_eq(out.header.depth, 8)
  assert_eq(out.palette.length(), 12)
}

///|
test "valid/empty palette_orders skips indexed rewrite safely" {
  let input = palette_fixture(4)
  let result = optimize_png(input, { ..Options::default(), palette_orders: [], })
  assert_exact(input, result.bytes)
  assert_true(
    result.report.candidates.iter().all(fn(c) { c.representation == Source }),
  )
}

///|
test "valid/cICP mDCV cLLI HDR metadata preserved on grayscale" {
  let input = fixture_gray(32, 8, fn(x, _) { (x * 4).to_byte() }, metadata=[
    (b"cICP", b"\x09\x10\x00\x01"),
    (b"mDCV", Bytes::make(24, b'\x01')),
    (b"cLLI", Bytes::make(8, b'\x02')),
  ])
  let result = optimize_png(input, Options::default())
  assert_exact(input, result.bytes)
  let out = decode_png(result.bytes, Limits::default())
  assert_eq(
    find_chunk(out.before, b"cICP").unwrap().payload.to_owned(),
    b"\x09\x10\x00\x01",
  )
  assert_eq(
    find_chunk(out.before, b"mDCV").unwrap().payload.to_owned(),
    Bytes::make(24, b'\x01'),
  )
  assert_eq(
    find_chunk(out.before, b"cLLI").unwrap().payload.to_owned(),
    Bytes::make(8, b'\x02'),
  )
}

///|
test "valid/sRGB and cHRM preserved on indexed input" {
  let pal = b"\x11\x22\x33\x44\x55\x66\x77\x88\x99"
  let input = fixture_indexed(48, 8, 8, pal, fn(x, _) { x % 2 }, before_plte=[
    (b"sRGB", b"\x00"),
    (b"cHRM", Bytes::make(32, b'\x05')),
  ])
  let result = optimize_png(input, Options::default())
  assert_exact(input, result.bytes)
  let out = decode_png(result.bytes, Limits::default())
  assert_eq(
    find_chunk(out.before, b"sRGB").unwrap().payload.to_owned(),
    b"\x00",
  )
  assert_eq(
    find_chunk(out.before, b"cHRM").unwrap().payload.to_owned(),
    Bytes::make(32, b'\x05'),
  )
}

///|
test "valid/multiple IDAT chunks decode identically" {
  let raw = b"\x00\x10\x20\x00\x30\x40"
  let compressed = @zlib.compress(raw[:])
  let mid = compressed.length() / 2
  let png = fixture_png([
    (b"IHDR", fixture_header(2, 2, 0)),
    (b"IDAT", compressed[:mid].to_owned()),
    (b"IDAT", compressed[mid:].to_owned()),
    (b"IEND", b""),
  ])
  let decoded = decode_png(png, Limits::default())
  assert_eq(decoded.rgba(0, 0), 0x101010FFU)
  assert_eq(decoded.rgba(1, 0), 0x202020FFU)
  assert_eq(decoded.rgba(0, 1), 0x303030FFU)
  assert_eq(decoded.rgba(1, 1), 0x404040FFU)
}

///|
test "valid/PNG error codes and details are stable" {
  assert_eq(InvalidPng("a").code(), "invalid_png")
  assert_eq(InvalidPng("a").detail(), "a")
  assert_eq(UnsupportedPng("b").code(), "unsupported_png")
  assert_eq(UnsupportedPng("b").detail(), "b")
  assert_eq(ResourceLimit("c").code(), "resource_limit")
  assert_eq(ResourceLimit("c").detail(), "c")
  assert_eq(InvalidOptions("d").code(), "invalid_options")
  assert_eq(InvalidOptions("d").detail(), "d")
}
