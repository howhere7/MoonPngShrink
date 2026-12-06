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
