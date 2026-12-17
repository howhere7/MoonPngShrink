///|
fn candidate_size(
  image : Decoded,
  encoding : Encoding,
  idat_size : Int32,
) -> Int32 {
  // Signature plus IHDR, IEND, and the IDAT envelope.
  let mut size = 57 + idat_size
  if !encoding.is_palette_rewrite {
    for chunk in image.before {
      size += chunk.raw.length()
    }
    for chunk in image.after {
      size += chunk.raw.length()
    }
    return size
  }
  let mut emitted_palette = false
  for chunk in image.before {
    match chunk.tag {
      b"PLTE" => {
        size += 12 + encoding.palette.length()
        if encoding.alpha.length() != 0 {
          size += 12 + encoding.alpha.length()
        }
        emitted_palette = true
      }
      b"tRNS" => ()
      b"bKGD" =>
        match encoding.remapped_bkgd {
          Some(data) => size += 12 + data.length()
          None => size += chunk.raw.length()
        }
      b"hIST" =>
        match encoding.remapped_hist {
          Some(data) => size += 12 + data.length()
          None => size += chunk.raw.length()
        }
      b"sBIT" =>
        match encoding.remapped_sbit {
          Some(data) => size += 12 + data.length()
          None => size += chunk.raw.length()
        }
      _ => size += chunk.raw.length()
    }
  }
  if !emitted_palette {
    size += 12 + encoding.palette.length()
    if encoding.alpha.length() != 0 {
      size += 12 + encoding.alpha.length()
    }
  }
  for chunk in image.after {
    size += chunk.raw.length()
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
  if !encoding.is_palette_rewrite {
    for chunk in image.before {
      png.write_bytesview(chunk.raw)
    }
  } else {
    let mut emitted_palette = false
    for chunk in image.before {
      match chunk.tag {
        b"PLTE" => {
          write_chunk(png, b"PLTE", encoding.palette[:])
          if encoding.alpha.length() != 0 {
            write_chunk(png, b"tRNS", encoding.alpha[:])
          }
          emitted_palette = true
        }
        b"tRNS" => ()
        b"bKGD" =>
          match encoding.remapped_bkgd {
            Some(data) =>
              if emitted_palette {
                write_chunk(png, b"bKGD", data[:])
              }
            None => png.write_bytesview(chunk.raw)
          }
        b"hIST" =>
          match encoding.remapped_hist {
            Some(data) => write_chunk(png, b"hIST", data[:])
            None => png.write_bytesview(chunk.raw)
          }
        b"sBIT" =>
          match encoding.remapped_sbit {
            Some(data) => write_chunk(png, b"sBIT", data[:])
            None => png.write_bytesview(chunk.raw)
          }
        _ => png.write_bytesview(chunk.raw)
      }
    }
    if !emitted_palette {
      write_chunk(png, b"PLTE", encoding.palette[:])
      if encoding.alpha.length() != 0 {
        write_chunk(png, b"tRNS", encoding.alpha[:])
      }
      if encoding.remapped_bkgd is Some(data) {
        write_chunk(png, b"bKGD", data[:])
      }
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
fn preserved_chunks(
  chunks : Array[Chunk],
  palette_rewrite : Bool,
) -> Array[BytesView] {
  let preserved = []
  for chunk in chunks {
    let is_rewritten = palette_rewrite &&
      (
        chunk.tag == b"tRNS" ||
        chunk.tag == b"PLTE" ||
        chunk.tag == b"bKGD" ||
        chunk.tag == b"hIST" ||
        chunk.tag == b"sBIT"
      )
    if !is_rewritten {
      preserved.push(chunk.raw)
    }
  }
  preserved
}

///|
fn hist_by_rgba(image : Decoded, hist_chunk : Chunk) -> Map[UInt32, Int32] {
  let totals : Map[UInt32, Int32] = Map([])
  let count = image.palette.length() / 3
  for i in 0..<count {
    let rgba = image.palette_rgba(i)
    let weight = (hist_chunk.payload[i * 2].to_int() << 8) |
      hist_chunk.payload[i * 2 + 1].to_int()
    if weight > 0 {
      let prev = match totals.get(rgba) {
        Some(v) => v
        None => 0
      }
      totals[rgba] = prev + weight
    }
  }
  totals
}

///|
fn verify_rewritten_metadata(source : Decoded, output : Decoded) -> Bool {
  // Check sBIT semantics.
  match
    (find_chunk(source.before, b"sBIT"), find_chunk(output.before, b"sBIT")) {
    (None, None) => ()
    (Some(a), Some(b)) =>
      if source.header.color == 0 && output.header.color == 3 {
        let g = a.payload[0]
        if b.payload.length() != 3 ||
          b.payload[0] != g ||
          b.payload[1] != g ||
          b.payload[2] != g {
          return false
        }
      } else if a.payload != b.payload {
        return false
      }
    _ => return false
  }
  // Check bKGD semantics.
  match
    (find_chunk(source.before, b"bKGD"), find_chunk(output.before, b"bKGD")) {
    (None, None) => ()
    (Some(a), Some(b)) =>
      if source.header.color == 3 && output.header.color == 3 {
        let src_rgba = source.palette_rgba(a.payload[0].to_int())
        let out_rgba = output.palette_rgba(b.payload[0].to_int())
        if src_rgba != out_rgba {
          return false
        }
      } else if (source.header.color == 2 || source.header.color == 6) &&
        output.header.color == 3 {
        let pos = b.payload[0].to_int() * 3
        for i in 0..<3 {
          if output.palette[pos + i] != a.payload[2 * i + 1] {
            return false
          }
        }
      } else if a.payload != b.payload {
        return false
      }
    _ => return false
  }
  // Check hIST semantics (total weight per unique RGBA must match).
  match
    (find_chunk(source.before, b"hIST"), find_chunk(output.before, b"hIST")) {
    (None, None) => ()
    (Some(a), Some(b)) =>
      if source.header.color == 3 && output.header.color == 3 {
        if hist_by_rgba(source, a) != hist_by_rgba(output, b) {
          return false
        }
      } else {
        return false
      }
    _ => return false
  }
  true
}

///|
fn candidate_matches(
  source : Decoded,
  bytes : Bytes,
  encoding : Encoding,
  limits : Limits,
) -> Bool {
  let output = decode_png(bytes, limits) catch { _ => return false }
  let rewritten = encoding.is_palette_rewrite
  if source.header.width != output.header.width ||
    source.header.height != output.header.height ||
    encoding.color != output.header.color ||
    encoding.depth != output.header.depth ||
    preserved_chunks(source.before, rewritten) !=
    preserved_chunks(output.before, rewritten) ||
    preserved_chunks(source.after, false) !=
    preserved_chunks(output.after, false) {
    return false
  }
  if rewritten && !verify_rewritten_metadata(source, output) {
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
