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
fn assert_depth(colors : Int32, depth : Int32) -> Unit raise {
  let source = decode_png(
    palette_fixture(colors),
    Limits::default(),
    allow_indexed=false,
  )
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
  let image = decode_png(
    palette_fixture(257),
    Limits::default(),
    allow_indexed=false,
  )
  assert_true(exact_palette(image) is None)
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
  let original = decode_png(input, Limits::default(), allow_indexed=false)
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
    decode_png(png, Limits::default(), allow_indexed=true),
  ) catch {
    e => Err(e)
  }
  assert_true(result is Err(InvalidPng(_)))
}
