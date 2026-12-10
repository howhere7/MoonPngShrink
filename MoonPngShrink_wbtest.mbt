///|
fn fixture_header(
  width : UInt32,
  height : UInt32,
  color : Byte,
  depth~ : Byte = 8,
  interlace~ : Byte = 0,
) -> Bytes {
  let header = @buffer.Buffer()
  header.write_uint_be(width)
  header.write_uint_be(height)
  header.write_byte(depth)
  header.write_byte(color)
  header.write_byte(0)
  header.write_byte(0)
  header.write_byte(interlace)
  header.to_bytes()
}

///|
fn fixture_png(chunks : Array[(Bytes, Bytes)]) -> Bytes {
  let png = @buffer.Buffer()
  png.write_bytes(png_signature)
  for chunk in chunks {
    write_chunk(png, chunk.0, chunk.1[:])
  }
  png.to_bytes()
}

///|
fn fixture_rgb(
  raw : Bytes,
  before~ : Array[(Bytes, Bytes)] = [],
  after~ : Array[(Bytes, Bytes)] = [],
) -> Bytes {
  fixture_png(
    [
      (b"IHDR", fixture_header(1, 1, 2)),
      ..before,
      (b"IDAT", @zlib.compress(raw[:])),
      ..after,
      (b"IEND", b""),
    ],
  )
}

///|
fn input_error(
  input : Bytes,
  expected : PngError,
  limits~ : Limits = Limits::default(),
) -> Unit raise {
  let result : Result[Decoded, PngError] = Ok(decode_png(input, limits)) catch {
    e => Err(e)
  }
  match result {
    Err(actual) => assert_true(actual.code() == expected.code())
    Ok(_) => fail("invalid input was accepted")
  }
}

///|
test "valid/rgb has an opaque fourth sample" {
  let decoded = decode_png(fixture_rgb(b"\x00\x01\x02\x03"), Limits::default())
  assert_eq(decoded.rgba(0, 0), 0x010203FFU)
}

///|
test "valid/rgb transparency leaves truecolor samples intact" {
  let input = fixture_rgb(b"\x00\x01\x02\x03", before=[
    (b"tRNS", b"\x00\x01\x00\x02\x00\x03"),
  ])
  let decoded = decode_png(input, Limits::default())
  assert_eq(decoded.rgba(0, 0), 0x01020300U)
}

///|
test "edge/png CRC uses the standard polynomial" {
  assert_eq(png_crc(b"123456789"[:]), 0xCBF43926U)
}

///|
test "edge/unknown safe chunks keep their original phase" {
  let png = fixture_rgb(b"\x00\x01\x02\x03", before=[(b"vpAg", b"a")], after=[
    (b"vpAg", b"b"),
  ])
  let image = decode_png(png, Limits::default())
  assert_eq(image.before[0].payload.to_owned(), b"a")
  assert_eq(image.after[0].payload.to_owned(), b"b")
  assert_false(image.blocks_rewrite)
}

///|
test "edge/unknown unsafe chunks block rewrites" {
  let png = fixture_rgb(b"\x00\x01\x02\x03", after=[(b"vpAG", b"a")])
  let image = decode_png(png, Limits::default())
  assert_true(image.blocks_rewrite)
}

///|
fn fixture_stream(idat : Bytes) -> Bytes {
  fixture_png([
    (b"IHDR", fixture_header(1, 1, 2)),
    (b"IDAT", idat),
    (b"IEND", b""),
  ])
}

///|
fn fixture_dimensions(
  width : UInt32,
  height : UInt32,
  color~ : Byte = 2,
  depth~ : Byte = 8,
  interlace~ : Byte = 0,
) -> Bytes {
  fixture_png([
    (b"IHDR", fixture_header(width, height, color, depth~, interlace~)),
    (b"IDAT", b""),
    (b"IEND", b""),
  ])
}

///|
fn corrupt_crc(bytes : Bytes) -> Bytes {
  Bytes::makei(bytes.length(), fn(i) {
    if i == bytes.length() - 1 {
      (bytes[i].to_int() ^ 1).to_byte()
    } else {
      bytes[i]
    }
  })
}

///|
fn truncate_zlib(raw : Bytes) -> Bytes {
  let bytes = @zlib.compress(raw[:])
  bytes[:bytes.length() - 1].to_owned()
}

///|
test "invalid/empty" {
  input_error(b"", InvalidPng(""))
}

///|
test "invalid/invalid signature" {
  input_error(b"bad-signature", InvalidPng(""))
}

///|
test "invalid/truncated envelope" {
  input_error(png_signature + b"\x00", InvalidPng(""))
}

///|
test "invalid/oversized chunk length" {
  input_error(
    png_signature + b"\xff\xff\xff\xffIHDR\x00\x00\x00\x00",
    InvalidPng(""),
  )
}

///|
test "invalid/invalid chunk CRC" {
  input_error(corrupt_crc(fixture_rgb(b"\x00\x01\x02\x03")), InvalidPng(""))
}

///|
test "invalid/first chunk is IDAT" {
  input_error(
    fixture_png([
      (b"IDAT", @zlib.compress(b"\x00\x01\x02\x03"[:])),
      (b"IHDR", fixture_header(1, 1, 2)),
      (b"IEND", b""),
    ]),
    InvalidPng(""),
  )
}

///|
test "invalid/wrong header length" {
  input_error(
    fixture_png([
      (b"IHDR", b""),
      (b"IDAT", @zlib.compress(b"\x00\x01\x02\x03"[:])),
      (b"IEND", b""),
    ]),
    InvalidPng(""),
  )
}

///|
test "invalid/duplicate IHDR" {
  input_error(
    fixture_png([
      (b"IHDR", fixture_header(1, 1, 2)),
      (b"IHDR", fixture_header(1, 1, 2)),
      (b"IDAT", @zlib.compress(b"\x00\x01\x02\x03"[:])),
      (b"IEND", b""),
    ]),
    InvalidPng(""),
  )
}

///|
test "invalid/width zero" {
  input_error(fixture_dimensions(0, 1), InvalidPng(""))
}

///|
test "invalid/height zero" {
  input_error(fixture_dimensions(1, 0), InvalidPng(""))
}

///|
test "invalid/width above 31 bit" {
  input_error(fixture_dimensions(0x80000000U, 1), InvalidPng(""))
}

///|
test "invalid/invalid color" {
  input_error(fixture_dimensions(1, 1, color=5), InvalidPng(""))
}

///|
test "invalid/invalid RGB depth" {
  input_error(fixture_dimensions(1, 1, depth=4), InvalidPng(""))
}

///|
test "invalid/invalid interlace byte" {
  input_error(fixture_dimensions(1, 1, interlace=2), InvalidPng(""))
}

///|
test "invalid/missing IDAT" {
  input_error(
    fixture_png([(b"IHDR", fixture_header(1, 1, 2)), (b"IEND", b"")]),
    InvalidPng(""),
  )
}

///|
test "invalid/missing IEND" {
  input_error(
    fixture_png([
      (b"IHDR", fixture_header(1, 1, 2)),
      (b"IDAT", @zlib.compress(b"\x00\x01\x02\x03"[:])),
    ]),
    InvalidPng(""),
  )
}

///|
test "invalid/nonempty IEND" {
  input_error(
    fixture_png([
      (b"IHDR", fixture_header(1, 1, 2)),
      (b"IDAT", @zlib.compress(b"\x00\x01\x02\x03"[:])),
      (b"IEND", b"x"),
    ]),
    InvalidPng(""),
  )
}

///|
test "invalid/bytes after IEND" {
  input_error(fixture_rgb(b"\x00\x01\x02\x03") + b"x", InvalidPng(""))
}

///|
test "invalid/nonconsecutive IDAT" {
  input_error(
    fixture_png([
      (b"IHDR", fixture_header(1, 1, 2)),
      (b"IDAT", @zlib.compress(b"\x00\x01\x02\x03"[:])),
      (b"vpAg", b""),
      (b"IDAT", b""),
      (b"IEND", b""),
    ]),
    InvalidPng(""),
  )
}

///|
test "invalid/empty IDAT" {
  input_error(fixture_stream(b""), InvalidPng(""))
}

///|
test "invalid/truncated zlib" {
  input_error(
    fixture_stream(truncate_zlib(b"\x00\x01\x02\x03")),
    InvalidPng(""),
  )
}

///|
test "invalid/invalid zlib checksum" {
  input_error(
    fixture_stream(corrupt_crc(@zlib.compress(b"\x00\x01\x02\x03"[:]))),
    InvalidPng(""),
  )
}

///|
test "invalid/trailing zlib data" {
  input_error(
    fixture_stream(@zlib.compress(b"\x00\x01\x02\x03"[:]) + b"x"),
    InvalidPng(""),
  )
}

///|
test "invalid/short scanline" {
  input_error(fixture_rgb(b"\x00\x01\x02"), InvalidPng(""))
}

///|
test "invalid/extra scanline byte" {
  input_error(fixture_rgb(b"\x00\x01\x02\x03\x04"), InvalidPng(""))
}

///|
test "invalid/unknown filter" {
  input_error(fixture_rgb(b"\x05\x01\x02\x03"), InvalidPng(""))
}

///|
test "invalid/empty palette" {
  input_error(
    fixture_rgb(b"\x00\x01\x02\x03", before=[(b"PLTE", b"")]),
    InvalidPng(""),
  )
}

///|
test "invalid/palette after IDAT" {
  input_error(
    fixture_rgb(b"\x00\x01\x02\x03", after=[(b"PLTE", b"abc")]),
    InvalidPng(""),
  )
}

///|
test "invalid/transparency wrong length" {
  input_error(
    fixture_rgb(b"\x00\x01\x02\x03", before=[(b"tRNS", b"abc")]),
    InvalidPng(""),
  )
}

///|
test "invalid/physical size after IDAT" {
  input_error(
    fixture_rgb(b"\x00\x01\x02\x03", after=[(b"pHYs", b"123456789")]),
    InvalidPng(""),
  )
}

///|
test "invalid/wrong time length" {
  input_error(
    fixture_rgb(b"\x00\x01\x02\x03", before=[(b"tIME", b"")]),
    InvalidPng(""),
  )
}

///|
test "invalid/duplicate gamma" {
  input_error(
    fixture_rgb(b"\x00\x01\x02\x03", before=[
      (b"gAMA", b"1234"),
      (b"gAMA", b"1234"),
    ]),
    InvalidPng(""),
  )
}

///|
test "invalid/letter required in type" {
  input_error(
    fixture_rgb(b"\x00\x01\x02\x03", before=[(b"vp0g", b"")]),
    InvalidPng(""),
  )
}

///|
test "edge/Adam7" {
  input_error(fixture_dimensions(1, 1, interlace=1), UnsupportedPng(""))
}

///|
test "edge/RGB16" {
  input_error(fixture_dimensions(1, 1, depth=16), UnsupportedPng(""))
}

///|
test "edge/grayscale 4-bit unsupported" {
  input_error(fixture_dimensions(1, 1, color=0, depth=4), UnsupportedPng(""))
}

///|
test "edge/grayscale 16-bit unsupported" {
  input_error(fixture_dimensions(1, 1, color=0, depth=16), UnsupportedPng(""))
}

///|
test "edge/grayscale-alpha 16-bit unsupported" {
  input_error(fixture_dimensions(1, 1, color=4, depth=16), UnsupportedPng(""))
}

///|
test "edge/animation" {
  input_error(
    fixture_rgb(b"\x00\x01\x02\x03", before=[(b"acTL", b"12345678")]),
    UnsupportedPng(""),
  )
}

///|
test "edge/unknown critical" {
  input_error(
    fixture_rgb(b"\x00\x01\x02\x03", before=[(b"VpAG", b"")]),
    UnsupportedPng(""),
  )
}

///|
test "edge/limit input bytes" {
  input_error(fixture_rgb(b"\x00\x01\x02\x03"), ResourceLimit(""), limits={
    ..Limits::default(),
    max_input_bytes: 16,
  })
}

///|
test "edge/limit pixel count" {
  input_error(fixture_dimensions(2, 2), ResourceLimit(""), limits={
    ..Limits::default(),
    max_pixels: 3,
  })
}

///|
test "edge/limit inflated bytes" {
  input_error(fixture_dimensions(2, 2), ResourceLimit(""), limits={
    ..Limits::default(),
    max_inflated_bytes: 13,
  })
}

///|
test "edge/limit chunk count" {
  input_error(
    fixture_rgb(b"\x00\x01\x02\x03", before=[(b"vpAg", b"")]),
    ResourceLimit(""),
    limits={ ..Limits::default(), max_chunks: 3, },
  )
}

///|
test "edge/limit dimensions multiplication" {
  input_error(fixture_dimensions(0x7fffffffU, 0x7fffffffU), ResourceLimit(""), limits={
    ..Limits::default(),
    max_pixels: 100,
  })
}

///|
test "invalid/iCCP compression method" {
  input_error(
    fixture_rgb(b"\x00\x01\x02\x03", before=[
      (b"iCCP", b"profile\x00\x01remaining"),
    ]),
    InvalidPng(""),
  )
}

///|
test "invalid/sPLT has no entries" {
  input_error(
    fixture_rgb(b"\x00\x01\x02\x03", before=[(b"sPLT", b"swatches\x00\x08")]),
    InvalidPng(""),
  )
}

///|
test "invalid/text keyword cannot be empty" {
  input_error(
    fixture_rgb(b"\x00\x01\x02\x03", before=[(b"tEXt", b"\x00text")]),
    InvalidPng(""),
  )
}

///|
test "invalid/iTXt missing translated keyword terminator" {
  input_error(
    fixture_rgb(b"\x00\x01\x02\x03", before=[
      (b"iTXt", b"label\x00\x00\x00en\x00unterminated"),
    ]),
    InvalidPng(""),
  )
}

///|
test "valid/text may follow image data" {
  let input = fixture_rgb(b"\x00\x01\x02\x03", after=[(b"tEXt", b"Title\x00x")])
  let image = decode_png(input, Limits::default())
  assert_eq(image.after[0].tag, b"tEXt")
}
