///|
fn magnitude(value : Int32) -> Int32 {
  if value < 0 {
    -value
  } else {
    value
  }
}

///|
fn predictor(
  filter : Int32,
  left : Int32,
  above : Int32,
  diagonal : Int32,
) -> Int32 {
  match filter {
    1 => left
    2 => above
    3 => (left + above) / 2
    4 => {
      let p = left + above - diagonal
      let a = magnitude(p - left)
      let b = magnitude(p - above)
      let c = magnitude(p - diagonal)
      if a <= b && a <= c {
        left
      } else if b <= c {
        above
      } else {
        diagonal
      }
    }
    _ => 0
  }
}

///|
fn unfilter(data : Bytes, header : Header) -> FixedArray[Byte] raise PngError {
  let { stride, height, bpp, .. } = header
  let rows = FixedArray::make(stride * height, b'\x00')
  for y = 0; y < height; y = y + 1 {
    let start = y * stride
    let filtered_start = start + y
    let filter = data[filtered_start].to_int()
    if filter > 4 {
      raise InvalidPng("invalid row filter")
    }
    for x = 0; x < stride; x = x + 1 {
      let p = start + x
      let left = if x >= bpp { rows[p - bpp].to_int() } else { 0 }
      let above = if y > 0 { rows[p - stride].to_int() } else { 0 }
      let diagonal = if y > 0 && x >= bpp {
        rows[p - stride - bpp].to_int()
      } else {
        0
      }
      rows[p] = (data[filtered_start + x + 1].to_int() +
      predictor(filter, left, above, diagonal)).to_byte()
    }
  }
  rows
}

///|
fn encode_filter(
  kind : Int32,
  rows : FixedArray[Byte],
  row : Int32,
  stride : Int32,
  bpp : Int32,
  destination : FixedArray[Byte],
  offset : Int32,
) -> Int64 {
  let mut score = 0L
  let row_start = row * stride
  for x in 0..<stride {
    let p = row_start + x
    let raw = rows[p].to_int()
    let left = if x >= bpp { rows[p - bpp].to_int() } else { 0 }
    let above = if row > 0 { rows[p - stride].to_int() } else { 0 }
    let diagonal = if row > 0 && x >= bpp {
      rows[p - stride - bpp].to_int()
    } else {
      0
    }
    let residual = (raw - predictor(kind, left, above, diagonal)) & 255
    destination[offset + x] = residual.to_byte()
    score += (if residual < 128 { residual } else { 256 - residual }).to_int64()
  }
  score
}

///|
fn filter_rows(encoding : Encoding, height : Int32, filter : Filter) -> Bytes {
  let { stride, bpp, rows, .. } = encoding
  let out = FixedArray::make((stride + 1) * height, b'\x00')
  let trial = FixedArray::make(
    if filter == Adaptive {
      stride
    } else {
      0
    },
    b'\x00',
  )
  for y in 0..<height {
    let offset = y * (stride + 1)
    match filter {
      Adaptive => {
        let mut best = 0
        let mut score = encode_filter(0, rows, y, stride, bpp, out, offset + 1)
        for kind in 1..<5 {
          let current = encode_filter(kind, rows, y, stride, bpp, trial, 0)
          if current < score {
            trial.blit_to(out, len=stride, dst_offset=offset + 1)
            score = current
            best = kind
          }
        }
        out[offset] = best.to_byte()
      }
      fixed => {
        let kind = match fixed {
          NoneFilter => 0
          Sub => 1
          Up => 2
          Average => 3
          Paeth => 4
          Adaptive => 0
        }
        out[offset] = kind.to_byte()
        ignore(encode_filter(kind, rows, y, stride, bpp, out, offset + 1))
      }
    }
  }
  Bytes::makei(out.length(), fn(i) { out[i] })
}
