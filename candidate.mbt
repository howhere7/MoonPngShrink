///|
fn candidate_size(
  image : Decoded,
  encoding : Encoding,
  idat_size : Int32,
) -> Int32 {
  // Signature plus IHDR, IEND, and the IDAT envelope.
  let mut size = 57 + idat_size
  for chunk in image.before {
    if encoding.color != 3 || chunk.tag != b"tRNS" {
      size += chunk.raw.length()
    }
  }
  for chunk in image.after {
    size += chunk.raw.length()
  }
  if encoding.color == 3 {
    size += 12 + encoding.palette.length()
    if encoding.alpha.length() != 0 {
      size += 12 + encoding.alpha.length()
    }
  }
  size
}

///|
fn assemble(
  image : Decoded,
  encoding : Encoding,
  compressed : Bytes,
  size : Int32,
) -> Bytes {
  let png = @buffer.Buffer(size_hint=size)
  png.write_bytes(png_signature)
  let header = @buffer.Buffer(size_hint=13)
  header.write_int_be(image.header.width)
  header.write_int_be(image.header.height)
  header.write_byte(encoding.depth.to_byte())
  header.write_byte(encoding.color.to_byte())
  header.write_bytes(b"\x00\x00\x00")
  write_chunk(png, b"IHDR", header.to_bytes()[:])
  for chunk in image.before {
    if encoding.color != 3 || chunk.tag != b"tRNS" {
      png.write_bytesview(chunk.raw)
    }
  }
  if encoding.color == 3 {
    write_chunk(png, b"PLTE", encoding.palette[:])
    if encoding.alpha.length() != 0 {
      write_chunk(png, b"tRNS", encoding.alpha[:])
    }
  }
  write_chunk(png, b"IDAT", compressed[:])
  for chunk in image.after {
    png.write_bytesview(chunk.raw)
  }
  write_chunk(png, b"IEND", b""[:])
  png.to_bytes()
}

///|
fn preserved_chunks(chunks : Array[Chunk], converts : Bool) -> Array[BytesView] {
  let preserved = []
  for chunk in chunks {
    if !converts || (chunk.tag != b"tRNS" && chunk.tag != b"PLTE") {
      preserved.push(chunk.raw)
    }
  }
  preserved
}

///|
fn candidate_matches(
  source : Decoded,
  bytes : Bytes,
  encoding : Encoding,
  limits : Limits,
) -> Bool {
  let output = decode_png(bytes, limits, allow_indexed=true) catch {
    _ => return false
  }
  let converts = encoding.color == 3
  if source.header.width != output.header.width ||
    source.header.height != output.header.height ||
    encoding.color != output.header.color ||
    encoding.depth != output.header.depth ||
    preserved_chunks(source.before, converts) !=
    preserved_chunks(output.before, converts) ||
    preserved_chunks(source.after, false) !=
    preserved_chunks(output.after, false) {
    return false
  }
  for y in 0..<source.header.height {
    for x in 0..<source.header.width {
      if source.rgba(x, y) != output.rgba(x, y) {
        return false
      }
    }
  }
  true
}
