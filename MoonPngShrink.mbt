///|
/// Input limits applied before allocating scanlines.
#derive(Eq, Debug)
pub(all) struct Limits {
  max_input_bytes : Int32
  max_pixels : Int32
  max_inflated_bytes : Int32
  max_chunks : Int32
}

///|
/// Default input limits for the portable optimizer.
pub fn Limits::default() -> Limits {
  {
    max_input_bytes: 64 * 1024 * 1024,
    max_pixels: 12 * 1024 * 1024,
    max_inflated_bytes: 64 * 1024 * 1024,
    max_chunks: 4096,
  }
}

///|
/// A malformed input, an unsupported PNG feature, an input limit, or invalid options.
#derive(Eq, Debug)
pub(all) suberror PngError {
  InvalidPng(String)
  UnsupportedPng(String)
  ResourceLimit(String)
  InvalidOptions(String)
}

///|
/// Stable code for programmatic handling or reporting.
pub fn PngError::code(self : PngError) -> String {
  match self {
    InvalidPng(_) => "invalid_png"
    UnsupportedPng(_) => "unsupported_png"
    ResourceLimit(_) => "resource_limit"
    InvalidOptions(_) => "invalid_options"
  }
}

///|
/// Diagnostic detail for the corresponding error code.
pub fn PngError::detail(self : PngError) -> String {
  match self {
    InvalidPng(message)
    | UnsupportedPng(message)
    | ResourceLimit(message)
    | InvalidOptions(message) => message
  }
}

///|
let png_signature : Bytes = b"\x89PNG\r\n\x1a\n"

///|
let crc_table : FixedArray[UInt32] = FixedArray::makei(256, fn(i) {
  let mut crc = i.reinterpret_as_uint()
  for _ in 0..<8 {
    crc = if (crc & 1U) == 0 { crc >> 1 } else { (crc >> 1) ^ 0xedb88320U }
  }
  crc
})

///|
fn crc_update(initial : UInt32, data : BytesView) -> UInt32 {
  let mut crc = initial
  for byte in data {
    crc = (crc >> 8) ^
      crc_table[((crc ^ byte.to_uint()) & 255U).reinterpret_as_int()]
  }
  crc
}

///|
fn png_crc(data : BytesView) -> UInt32 {
  crc_update(0xffffffffU, data) ^ 0xffffffffU
}

///|
fn uint_at(data : BytesView, offset : Int32) -> UInt32 {
  (data[offset].to_uint() << 24) |
  (data[offset + 1].to_uint() << 16) |
  (data[offset + 2].to_uint() << 8) |
  data[offset + 3].to_uint()
}

///|
fn write_chunk(out : @buffer.Buffer, tag : Bytes, data : BytesView) -> Unit {
  out.write_int_be(data.length())
  out.write_bytes(tag)
  out.write_bytesview(data)
  out.write_uint_be(
    crc_update(crc_update(0xffffffffU, tag[:]), data) ^ 0xffffffffU,
  )
}
