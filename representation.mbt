///|
priv struct Encoding {
  depth : Int32
  color : Int32
  stride : Int32
  bpp : Int32
  rows : FixedArray[Byte]
  palette : Bytes
  alpha : Bytes
}

///|
fn source_encoding(image : Decoded) -> Encoding {
  let { depth, color, stride, bpp, .. } = image.header
  { depth, color, stride, bpp, rows: image.rows, palette: b"", alpha: b"", }
}

///|
fn permits_palette(image : Decoded) -> Bool {
  !image.before
  .iter()
  .any(fn(chunk) {
    match chunk.tag {
      b"PLTE" | b"sBIT" | b"bKGD" | b"hIST" | b"sPLT" => true
      _ => false
    }
  })
}

///|
fn exact_palette(image : Decoded) -> Encoding? {
  let { width, height, .. } = image.header
  let indices : Map[UInt32, Int32] = Map([])
  let colors = []
  // Encounter order keeps palette indices deterministic across backends.
  for y in 0..<height {
    for x in 0..<width {
      let color = image.rgba(x, y)
      if !indices.contains(color) {
        if colors.length() == 256 {
          return None
        }
        indices[color] = colors.length()
        colors.push(color)
      }
    }
  }
  let depth = match colors.length() {
    1 | 2 => 1
    3..<=4 => 2
    5..<=16 => 4
    _ => 8
  }
  let stride = (width * depth + 7) / 8
  let rows = FixedArray::make(stride * height, b'\x00')
  for y in 0..<height {
    for x in 0..<width {
      let idx = indices[image.rgba(x, y)]
      let bit = x * depth
      let pos = y * stride + bit / 8
      rows[pos] = (rows[pos].to_int() | (idx << (8 - depth - bit % 8))).to_byte()
    }
  }
  let palette = @buffer.Buffer(size_hint=colors.length() * 3)
  let mut alpha_length = 0
  for i, color in colors {
    palette.write_byte((color >> 24).to_byte())
    palette.write_byte((color >> 16).to_byte())
    palette.write_byte((color >> 8).to_byte())
    if (color & 255U) != 255U {
      alpha_length = i + 1
    }
  }
  Some({
    depth,
    color: 3,
    stride,
    bpp: 1,
    rows,
    palette: palette.to_bytes(),
    alpha: Bytes::makei(alpha_length, fn(i) { colors[i].to_byte() }),
  })
}
