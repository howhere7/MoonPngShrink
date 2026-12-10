///|
priv struct Header {
  width : Int32
  height : Int32
  color : Int32
  depth : Int32
  stride : Int32
  bpp : Int32
}

///|
priv struct Chunk {
  tag : Bytes
  payload : BytesView
  raw : BytesView
}

///|
priv struct Decoded {
  header : Header
  rows : FixedArray[Byte]
  palette : BytesView
  transparency : BytesView
  before : Array[Chunk]
  after : Array[Chunk]
  blocks_rewrite : Bool
}

///|
fn read_header(data : BytesView, limits : Limits) -> Header raise PngError {
  if data.length() != 13 {
    raise InvalidPng("IHDR must contain 13 bytes")
  }
  let width = uint_at(data, 0).reinterpret_as_int()
  let height = uint_at(data, 4).reinterpret_as_int()
  if width <= 0 || height <= 0 {
    raise InvalidPng("dimensions must be between 1 and 2^31-1")
  }
  let depth = data[8].to_int()
  let color = data[9].to_int()
  let valid_depth = match color {
    0 => depth == 1 || depth == 2 || depth == 4 || depth == 8 || depth == 16
    2 | 4 | 6 => depth == 8 || depth == 16
    3 => depth == 1 || depth == 2 || depth == 4 || depth == 8
    _ => false
  }
  if !valid_depth || data[10] != 0 || data[11] != 0 || data[12] > 1 {
    raise InvalidPng("invalid PNG color type, depth, or method")
  }
  if data[12] == 1 {
    raise UnsupportedPng("Adam7 interlace")
  }
  let bpp = match color {
    0 if depth == 8 => 1
    2 if depth == 8 => 3
    3 => 1
    4 if depth == 8 => 2
    6 if depth == 8 => 4
    _ =>
      raise UnsupportedPng(
        "input must be 8-bit grayscale, grayscale-alpha, RGB, RGBA, or 1/2/4/8-bit indexed",
      )
  }
  if width.to_int64() * height.to_int64() > limits.max_pixels.to_int64() {
    raise ResourceLimit("pixel count")
  }
  let stride = if color == 3 {
    (width.to_int64() * depth.to_int64() + 7L) / 8L
  } else {
    width.to_int64() * bpp.to_int64()
  }
  if (stride + 1L) * height.to_int64() > limits.max_inflated_bytes.to_int64() {
    raise ResourceLimit("inflated scanline size")
  }
  { width, height, color, depth, stride: stride.to_int(), bpp, }
}

///|
fn check_limits(limits : Limits) -> Unit raise PngError {
  if limits.max_input_bytes <= 0 ||
    limits.max_input_bytes > 128 * 1024 * 1024 ||
    limits.max_pixels <= 0 ||
    limits.max_pixels > 32 * 1024 * 1024 ||
    limits.max_inflated_bytes <= 0 ||
    limits.max_inflated_bytes > 160 * 1024 * 1024 ||
    limits.max_chunks < 3 ||
    limits.max_chunks > 65536 {
    raise InvalidOptions("input limits outside supported range")
  }
}

///|
fn read_chunk(input : Bytes, offset : Int32) -> (Chunk, Int32) raise PngError {
  let available = input.length() - offset - 12
  if available < 0 {
    raise InvalidPng("truncated chunk envelope")
  }
  let length = uint_at(input[:], offset).reinterpret_as_int()
  if length < 0 || length > available {
    raise InvalidPng("chunk exceeds input")
  }
  let tag_start = offset + 4
  let payload_start = offset + 8
  let crc_start = payload_start + length
  let tag = input[tag_start:payload_start].to_owned()
  for b in tag {
    let ch = b.to_int()
    if !((ch >= 65 && ch <= 90) || (ch >= 97 && ch <= 122)) {
      raise InvalidPng("non-letter PNG chunk name")
    }
  }
  if png_crc(input[tag_start:crc_start]) != uint_at(input[:], crc_start) {
    raise InvalidPng("chunk CRC mismatch")
  }
  let next = crc_start + 4
  (
    { tag, payload: input[payload_start:crc_start], raw: input[offset:next], },
    next,
  )
}

///|
fn separator(data : BytesView, start : Int32) -> Int32 {
  for i in start..<data.length() {
    if data[i] == 0 {
      return i
    }
  }
  data.length()
}

///|
fn check_keyword(data : BytesView) -> Int32 raise PngError {
  let end = separator(data[:data.length().min(80)], 0)
  if end == 0 || end >= 80 || end == data.length() {
    raise InvalidPng("missing or oversized PNG keyword")
  }
  let mut space = true
  for i in 0..<end {
    let code = data[i].to_int()
    if code < 32 || (code > 126 && code < 161) || (code == 32 && space) {
      raise InvalidPng("invalid PNG keyword")
    }
    space = code == 32
  }
  if space {
    raise InvalidPng("PNG keyword ends in a space")
  }
  end
}

///|
fn check_text_layout(chunk : Chunk) -> Unit raise PngError {
  let payload = chunk.payload
  let body = check_keyword(payload) + 1
  let size = payload.length()
  let valid = match chunk.tag {
    b"tEXt" => separator(payload, body) == size
    b"zTXt" | b"iCCP" => body + 7 <= size && payload[body] == 0
    b"iTXt" =>
      if body + 4 > size ||
        payload[body] > 1 ||
        (payload[body] == 1 && payload[body + 1] != 0) {
        false
      } else {
        let language_end = separator(payload, body + 2)
        let title_end = separator(payload, language_end + 1)
        title_end < size && (payload[body] == 0 || title_end + 7 <= size)
      }
    _ =>
      if body == size {
        false
      } else {
        let depth = payload[body].to_int()
        let entry_size = if depth == 8 { 6 } else { 10 }
        let remaining = size - body - 1
        (depth == 8 || depth == 16) &&
        remaining > 0 &&
        remaining % entry_size == 0
      }
  }
  if !valid {
    raise InvalidPng("invalid PNG text, profile or suggested palette layout")
  }
}

///|
fn check_metadata(
  chunk : Chunk,
  header : Header,
  after_idat : Bool,
  palette_size : Int32,
  seen : Map[Bytes, Unit],
) -> Bool raise PngError {
  let tag = chunk.tag
  let size = chunk.payload.length()
  let before_palette = match tag {
    b"cHRM"
    | b"gAMA"
    | b"iCCP"
    | b"sBIT"
    | b"sRGB"
    | b"cICP"
    | b"mDCV"
    | b"cLLI" => true
    _ => false
  }
  let before_idat = before_palette ||
    tag == b"bKGD" ||
    tag == b"hIST" ||
    tag == b"pHYs" ||
    tag == b"sPLT"
  if (before_idat && after_idat) || (before_palette && palette_size > 0) {
    raise InvalidPng("metadata chunk out of order")
  }
  let known = match tag {
    b"cHRM" => size == 32
    b"gAMA" => size == 4 && uint_at(chunk.payload, 0) != 0
    b"iCCP" => {
      check_text_layout(chunk)
      true
    }
    b"sBIT" => {
      let expected = match header.color {
        0 => 1
        2 | 3 => 3
        4 => 2
        6 => 4
        _ => 0
      }
      size == expected && chunk.payload.iter().all(fn(v) { v >= 1 && v <= 8 })
    }
    b"sRGB" => size == 1 && chunk.payload[0] <= 3
    b"cICP" => size == 4 && chunk.payload[2] == 0 && chunk.payload[3] <= 1
    b"mDCV" => size == 24
    b"cLLI" => size == 8
    b"bKGD" =>
      match header.color {
        0 | 4 => size == 2 && chunk.payload[0] == 0
        2 | 6 =>
          size == 6 &&
          chunk.payload[0] == 0 &&
          chunk.payload[2] == 0 &&
          chunk.payload[4] == 0
        3 =>
          size == 1 &&
          palette_size > 0 &&
          chunk.payload[0].to_int() < palette_size
        _ => false
      }
    b"hIST" => palette_size > 0 && size == palette_size * 2
    b"pHYs" => size == 9 && chunk.payload[8] <= 1
    b"tIME" => size == 7
    b"sPLT" | b"tEXt" | b"zTXt" | b"iTXt" => {
      check_text_layout(chunk)
      return true
    }
    _ => return false
  }
  if !known {
    raise InvalidPng("invalid metadata chunk payload")
  }
  if seen.contains(tag) {
    raise InvalidPng("duplicate metadata chunk")
  }
  seen[tag] = ()
  true
}

///|
fn decode_png(input : Bytes, limits : Limits) -> Decoded raise PngError {
  check_limits(limits)
  if input.length() > limits.max_input_bytes {
    raise ResourceLimit("input byte size")
  }
  if input.length() < 8 || !input[:8].equal_to_bytes(png_signature) {
    raise InvalidPng("invalid PNG signature")
  }
  let (first, start) = read_chunk(input, 8)
  if first.tag != b"IHDR" {
    raise InvalidPng("IHDR must be first")
  }
  let header = read_header(first.payload, limits)
  let before = []
  let after = []
  let seen : Map[Bytes, Unit] = Map([])
  let idat = @buffer.Buffer()
  let mut palette = b""[:]
  let mut transparency = b""[:]
  let mut started = false
  let mut ended = false
  let mut finished = false
  let mut blocks_rewrite = false
  let mut count = 1
  let mut offset = start
  while offset < input.length() {
    if count == limits.max_chunks {
      raise ResourceLimit("chunk count")
    }
    let (chunk, next) = read_chunk(input, offset)
    offset = next
    count += 1
    if started && chunk.tag != b"IDAT" {
      ended = true
    }
    match chunk.tag {
      b"IHDR" => raise InvalidPng("duplicate IHDR")
      b"IEND" => {
        if !started || chunk.payload.length() != 0 || offset != input.length() {
          raise InvalidPng("invalid IEND or trailing bytes")
        }
        finished = true
        break
      }
      b"IDAT" => {
        if ended || (header.color == 3 && palette.length() == 0) {
          raise InvalidPng("IDAT order or missing PLTE")
        }
        started = true
        idat.write_bytesview(chunk.payload)
        continue
      }
      b"PLTE" => {
        let size = chunk.payload.length()
        if header.color == 0 ||
          header.color == 4 ||
          started ||
          palette.length() > 0 ||
          transparency.length() > 0 ||
          seen.contains(b"bKGD") ||
          size == 0 ||
          size > 768 ||
          size % 3 != 0 ||
          (header.color == 3 && size / 3 > 1 << header.depth) {
          raise InvalidPng("invalid PLTE")
        }
        palette = chunk.payload
      }
      b"tRNS" => {
        let size = chunk.payload.length()
        let valid = match header.color {
          0 => size == 2 && chunk.payload[0] == 0
          2 =>
            size == 6 &&
            chunk.payload[0] == 0 &&
            chunk.payload[2] == 0 &&
            chunk.payload[4] == 0
          3 => size > 0 && size <= palette.length() / 3
          _ => false
        }
        if started || transparency.length() > 0 || !valid {
          raise InvalidPng("invalid tRNS")
        }
        transparency = chunk.payload
      }
      b"acTL" | b"fcTL" | b"fdAT" => raise UnsupportedPng("animated PNG")
      tag => {
        if (tag[0].to_int() & 32) == 0 {
          raise UnsupportedPng("unknown critical chunk")
        }
        let known = check_metadata(
          chunk,
          header,
          started,
          palette.length() / 3,
          seen,
        )
        if !known && (tag[3].to_int() & 32) == 0 {
          blocks_rewrite = true
        }
      }
    }
    if started {
      after.push(chunk)
    } else {
      before.push(chunk)
    }
  }
  if !finished {
    raise InvalidPng("missing IEND")
  }
  let scanline_size = (header.stride + 1) * header.height
  let compressed = idat.to_bytes()
  if compressed.length() < 2 || (compressed[1].to_int() & 32) != 0 {
    raise InvalidPng("invalid PNG zlib header or preset dictionary")
  }
  let filtered = @zlib.decompress(compressed[:], max_output=scanline_size) catch {
    _ => raise InvalidPng("invalid, truncated or oversized PNG zlib stream")
  }
  if filtered.length() != scanline_size {
    raise InvalidPng("inflated scanline size differs from IHDR")
  }
  let rows = unfilter(filtered, header)
  let image = {
    header,
    rows,
    palette,
    transparency,
    before,
    after,
    blocks_rewrite,
  }
  if header.color == 3 {
    for y = 0; y < header.height; y = y + 1 {
      for x = 0; x < header.width; x = x + 1 {
        if image.index_at(x, y) >= palette.length() / 3 {
          raise InvalidPng("pixel refers to an absent palette entry")
        }
      }
    }
  }
  image
}

///|
fn Decoded::index_at(self : Decoded, x : Int32, y : Int32) -> Int32 {
  let bit = x * self.header.depth
  let sample = self.rows[y * self.header.stride + bit / 8].to_int()
  (sample >> (8 - self.header.depth - bit % 8)) & ((1 << self.header.depth) - 1)
}

///|
fn Decoded::palette_rgba(self : Decoded, idx : Int32) -> UInt32 {
  let alpha = if idx < self.transparency.length() {
    self.transparency[idx].to_uint()
  } else {
    255U
  }
  let p = idx * 3
  (self.palette[p].to_uint() << 24) |
  (self.palette[p + 1].to_uint() << 16) |
  (self.palette[p + 2].to_uint() << 8) |
  alpha
}

///|
fn Decoded::rgba(self : Decoded, x : Int32, y : Int32) -> UInt32 {
  match self.header.color {
    0 => {
      let g = self.rows[y * self.header.stride + x]
      let alpha = if self.transparency.length() != 0 &&
        g == self.transparency[1] {
        0U
      } else {
        255U
      }
      let gu = g.to_uint()
      (gu << 24) | (gu << 16) | (gu << 8) | alpha
    }
    3 => self.palette_rgba(self.index_at(x, y))
    4 => {
      let p = y * self.header.stride + x * 2
      let gu = self.rows[p].to_uint()
      let alpha = self.rows[p + 1].to_uint()
      (gu << 24) | (gu << 16) | (gu << 8) | alpha
    }
    _ => {
      let p = y * self.header.stride + x * self.header.bpp
      let r = self.rows[p]
      let g = self.rows[p + 1]
      let b = self.rows[p + 2]
      let alpha = if self.header.color == 6 {
        self.rows[p + 3].to_uint()
      } else if self.transparency.length() != 0 &&
        r == self.transparency[1] &&
        g == self.transparency[3] &&
        b == self.transparency[5] {
        0U
      } else {
        255U
      }
      (r.to_uint() << 24) | (g.to_uint() << 16) | (b.to_uint() << 8) | alpha
    }
  }
}
