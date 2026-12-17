///|
/// Deterministic ordering strategies for palette entries.
#derive(Eq, Debug, ToJson)
pub(all) enum PaletteOrder {
  Encounter
  AlphaFrequency
  Luminance
}

///|
priv struct Encoding {
  depth : Int32
  color : Int32
  stride : Int32
  bpp : Int32
  rows : FixedArray[Byte]
  palette : Bytes
  alpha : Bytes
  palette_order : PaletteOrder?
  remapped_bkgd : Bytes?
  remapped_hist : Bytes?
  remapped_sbit : Bytes?
  is_palette_rewrite : Bool
}

///|
priv struct PaletteEntry {
  rgba : UInt32
  encounter : Int32
  freq : Int64
  hist : Int32
}

///|
fn source_encoding(image : Decoded) -> Encoding {
  let { depth, color, stride, bpp, .. } = image.header
  {
    depth,
    color,
    stride,
    bpp,
    rows: image.rows,
    palette: b"",
    alpha: b"",
    palette_order: None,
    remapped_bkgd: None,
    remapped_hist: None,
    remapped_sbit: None,
    is_palette_rewrite: false,
  }
}

///|
fn find_chunk(chunks : Array[Chunk], tag : Bytes) -> Chunk? {
  for chunk in chunks {
    if chunk.tag == tag {
      return Some(chunk)
    }
  }
  None
}

///|
/// Check whether a non-indexed PNG can legally be converted to an indexed PNG
/// while preserving all metadata semantics.
fn permits_palette(image : Decoded) -> Bool {
  if image.header.color == 3 {
    return true
  }
  for chunk in image.before {
    match chunk.tag {
      b"PLTE" | b"hIST" | b"sPLT" => return false
      b"bKGD" if image.header.color == 0 || image.header.color == 4 =>
        return false
      // An indexed PNG requires an RGB profile. Keep the original gray profile.
      b"iCCP" if image.header.color == 0 || image.header.color == 4 =>
        return false
      b"sBIT" =>
        // Grayscale (color 0, 1-byte sBIT) maps to 3-byte RGB sBIT [s, s, s].
        // RGB (color 2, 3-byte sBIT) keeps its 3-byte sBIT.
        // Grayscale-alpha (4) and RGBA (6) carry an alpha sBIT that indexed PNG cannot represent.
        if image.header.color != 0 && image.header.color != 2 {
          return false
        }
      _ => ()
    }
  }
  true
}

///|
fn palette_depth_for(count : Int32) -> Int32 {
  match count {
    1 | 2 => 1
    3..<=4 => 2
    5..<=16 => 4
    _ => 8
  }
}

///|
fn luminance_key(rgba : UInt32) -> Int32 {
  let r = ((rgba >> 24) & 255U).reinterpret_as_int()
  let g = ((rgba >> 16) & 255U).reinterpret_as_int()
  let b = ((rgba >> 8) & 255U).reinterpret_as_int()
  // Integer Rec. 601 luma approximation for deterministic ordering.
  299 * r + 587 * g + 114 * b
}

///|
fn compare_uint(a : UInt32, b : UInt32) -> Int32 {
  if a < b {
    -1
  } else if a > b {
    1
  } else {
    0
  }
}

///|
fn compare_int64_desc(a : Int64, b : Int64) -> Int32 {
  if a > b {
    -1
  } else if a < b {
    1
  } else {
    0
  }
}

///|
fn sort_palette_entries(
  entries : Array[PaletteEntry],
  order : PaletteOrder,
) -> Array[PaletteEntry] {
  let sorted = entries.copy()
  match order {
    Encounter => sorted.sort_by(fn(a, b) { a.encounter - b.encounter })
    AlphaFrequency =>
      sorted.sort_by(fn(a, b) {
        let a_trans = (a.rgba & 255U) != 255U
        let b_trans = (b.rgba & 255U) != 255U
        if a_trans != b_trans {
          if a_trans {
            -1
          } else {
            1
          }
        } else {
          let by_freq = compare_int64_desc(a.freq, b.freq)
          if by_freq != 0 {
            by_freq
          } else {
            compare_uint(a.rgba, b.rgba)
          }
        }
      })
    Luminance =>
      sorted.sort_by(fn(a, b) {
        let a_trans = (a.rgba & 255U) != 255U
        let b_trans = (b.rgba & 255U) != 255U
        if a_trans != b_trans {
          if a_trans {
            -1
          } else {
            1
          }
        } else {
          let by_luma = luminance_key(a.rgba) - luminance_key(b.rgba)
          if by_luma != 0 {
            by_luma
          } else {
            compare_uint(a.rgba, b.rgba)
          }
        }
      })
  }
  sorted
}

///|
/// Collect unique straight-RGBA entries and frequencies for palette generation
/// or indexed PNG re-optimization. Returns None if more than 256 colors exist
/// or if indexed metadata (such as overflowing hIST merges) prevents rewriting.
priv struct PaletteStats {
  entries : Array[PaletteEntry]
  bkgd_rgba : UInt32?
  has_hist : Bool
  remapped_sbit : Bytes?
}

///|
fn collect_palette_stats(image : Decoded) -> PaletteStats? {
  let { width, height, color, .. } = image.header
  if color == 3 {
    let old_count = image.palette.length() / 3
    let pixel_counts = FixedArray::make(old_count, 0L)
    for y in 0..<height {
      for x in 0..<width {
        let idx = image.index_at(x, y)
        pixel_counts[idx] += 1L
      }
    }
    let bkgd_chunk = find_chunk(image.before, b"bKGD")
    let hist_chunk = find_chunk(image.before, b"hIST")
    let bkgd_old_idx = match bkgd_chunk {
      Some(c) => Some(c.payload[0].to_int())
      None => None
    }
    let bkgd_rgba = match bkgd_old_idx {
      Some(idx) => Some(image.palette_rgba(idx))
      None => None
    }
    let merged : Map[UInt32, Int32] = Map([])
    let entries : Array[PaletteEntry] = []
    for old_idx in 0..<old_count {
      let freq = pixel_counts[old_idx]
      let hist_val = match hist_chunk {
        Some(c) =>
          (c.payload[old_idx * 2].to_int() << 8) |
          c.payload[old_idx * 2 + 1].to_int()
        None => 0
      }
      let is_bkgd = bkgd_old_idx == Some(old_idx)
      // Drop unused entries unless referenced by bKGD or carrying non-zero hIST weight.
      if freq == 0L && !is_bkgd && hist_val == 0 {
        continue
      }
      let rgba = image.palette_rgba(old_idx)
      match merged.get(rgba) {
        Some(pos) => {
          let prev = entries[pos]
          let new_hist = prev.hist + hist_val
          if hist_chunk is Some(_) && new_hist > 65535 {
            return None
          }
          entries[pos] = {
            rgba,
            encounter: prev.encounter,
            freq: prev.freq + freq,
            hist: new_hist,
          }
        }
        None => {
          merged[rgba] = entries.length()
          entries.push({ rgba, encounter: old_idx, freq, hist: hist_val, })
        }
      }
    }
    if entries.length() == 0 || entries.length() > 256 {
      return None
    }
    return Some({
      entries,
      bkgd_rgba,
      has_hist: hist_chunk is Some(_),
      remapped_sbit: None,
    })
  }
  // Non-indexed input: scan pixels in deterministic encounter order.
  let indices : Map[UInt32, Int32] = Map([])
  let entries : Array[PaletteEntry] = []
  for y in 0..<height {
    for x in 0..<width {
      let rgba = image.rgba(x, y)
      match indices.get(rgba) {
        Some(pos) => {
          let prev = entries[pos]
          entries[pos] = { ..prev, freq: prev.freq + 1L, }
        }
        None => {
          if entries.length() == 256 {
            return None
          }
          let pos = entries.length()
          indices[rgba] = pos
          entries.push({ rgba, encounter: pos, freq: 1L, hist: 0, })
        }
      }
    }
  }
  let remapped_sbit = match find_chunk(image.before, b"sBIT") {
    Some(c) if color == 0 => {
      let g = c.payload[0]
      Some(Bytes::makei(3, fn(_) { g }))
    }
    _ => None
  }
  let mut bkgd_rgba = None
  if find_chunk(image.before, b"bKGD") is Some(bg) {
    // A background is opaque even when the same RGB occurs with alpha.
    if color != 2 && color != 6 {
      return None
    }
    let rgba = (bg.payload[1].to_uint() << 24) |
      (bg.payload[3].to_uint() << 16) |
      (bg.payload[5].to_uint() << 8) |
      255U
    if !indices.contains(rgba) {
      if entries.length() == 256 {
        return None
      }
      entries.push({ rgba, encounter: entries.length(), freq: 0L, hist: 0, })
    }
    bkgd_rgba = Some(rgba)
  }
  Some({ entries, bkgd_rgba, has_hist: false, remapped_sbit, })
}

///|
fn build_palette_encoding(
  image : Decoded,
  stats : PaletteStats,
  order : PaletteOrder,
) -> Encoding {
  let { width, height, .. } = image.header
  let sorted = sort_palette_entries(stats.entries, order)
  let indices : Map[UInt32, Int32] = Map([])
  let palette_buf = @buffer.Buffer(size_hint=sorted.length() * 3)
  let mut alpha_length = 0
  for i, entry in sorted {
    indices[entry.rgba] = i
    palette_buf.write_byte((entry.rgba >> 24).to_byte())
    palette_buf.write_byte((entry.rgba >> 16).to_byte())
    palette_buf.write_byte((entry.rgba >> 8).to_byte())
    if (entry.rgba & 255U) != 255U {
      alpha_length = i + 1
    }
  }
  let depth = palette_depth_for(sorted.length())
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
  let remapped_bkgd = match stats.bkgd_rgba {
    Some(rgba) => Some(Bytes::make(1, indices[rgba].to_byte()))
    None => None
  }
  let remapped_hist = if stats.has_hist {
    let buf = @buffer.Buffer(size_hint=sorted.length() * 2)
    for entry in sorted {
      buf.write_byte((entry.hist >> 8).to_byte())
      buf.write_byte((entry.hist & 255).to_byte())
    }
    Some(buf.to_bytes())
  } else {
    None
  }
  {
    depth,
    color: 3,
    stride,
    bpp: 1,
    rows,
    palette: palette_buf.to_bytes(),
    alpha: Bytes::makei(alpha_length, fn(i) { sorted[i].rgba.to_byte() }),
    palette_order: Some(order),
    remapped_bkgd,
    remapped_hist,
    remapped_sbit: stats.remapped_sbit,
    is_palette_rewrite: true,
  }
}

///|
fn same_encoding_layout(a : Encoding, b : Encoding) -> Bool {
  a.depth == b.depth &&
  a.color == b.color &&
  a.palette == b.palette &&
  a.alpha == b.alpha &&
  a.remapped_bkgd == b.remapped_bkgd &&
  a.remapped_hist == b.remapped_hist &&
  a.remapped_sbit == b.remapped_sbit &&
  a.rows == b.rows
}
