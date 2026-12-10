///|
/// Candidate filters. Adaptive scores all five filters for each row.
#derive(Eq, Debug, ToJson)
pub(all) enum Filter {
  Adaptive
  NoneFilter
  Sub
  Up
  Average
  Paeth
}

///|
/// Source color type or an exact straight-RGBA palette.
#derive(Eq, Debug, ToJson)
pub(all) enum Representation {
  Source
  Indexed
}

///|
/// Settings for deterministic search. Work units estimate processing effort.
#derive(Eq, Debug)
pub(all) struct Options {
  limits : Limits
  max_candidates : Int32
  max_work : Int64
  levels : Array[Int32]
  allow_palette : Bool
  palette_orders : Array[PaletteOrder]
}

///|
/// Fast preset tuned for low-latency builds with a bounded candidate budget.
pub fn Options::fast() -> Options {
  {
    limits: Limits::default(),
    max_candidates: 8,
    max_work: 192L * 1024L * 1024L,
    levels: [6],
    allow_palette: true,
    palette_orders: [AlphaFrequency],
  }
}

///|
/// Default balanced budgets, palette orderings, and DEFLATE levels in search order.
pub fn Options::default() -> Options {
  {
    limits: Limits::default(),
    max_candidates: 24,
    max_work: 768L * 1024L * 1024L,
    levels: [6, 9],
    allow_palette: true,
    palette_orders: [AlphaFrequency, Encounter],
  }
}

///|
/// Deep preset exploring multiple palette orderings, all filters, and higher work budgets.
pub fn Options::deep() -> Options {
  {
    limits: Limits::default(),
    max_candidates: 64,
    max_work: 2048L * 1024L * 1024L,
    levels: [6, 9],
    allow_palette: true,
    palette_orders: [AlphaFrequency, Luminance, Encounter],
  }
}

///|
/// Complete file size and strategy for one attempted encoding.
#derive(Eq, Debug, ToJson)
pub struct Candidate {
  representation : Representation
  depth : Int32
  filter : Filter
  level : Int32
  palette_order : PaletteOrder?
  bytes : Int32
  verified : Bool
}

///|
/// Whether the returned bytes encode a strictly smaller file.
#derive(Eq, Debug, ToJson)
pub(all) enum Status {
  Optimized
  Unchanged
}

///|
/// Why the final result was selected. Search completion is recorded separately.
#derive(Eq, Debug, ToJson)
pub(all) enum Reason {
  Smaller
  NoSavings
  BudgetExhausted
  MetadataPolicy
}

///|
/// Versioned, deterministic statistics for a successful call.
#derive(Eq, Debug, ToJson)
pub struct Report {
  schema_version : Int32
  status : Status
  reason : Reason
  input_bytes : Int32
  output_bytes : Int32
  search_incomplete : Bool
  work_used : Int64
  chosen : Candidate?
  candidates : Array[Candidate]
}

///|
/// Result bytes and the corresponding search report.
pub struct Outcome {
  bytes : Bytes
  report : Report
}

///|
priv struct Search {
  options : Options
  image : Decoded
  candidates : Array[Candidate]
  mut remaining : Int64
  mut incomplete : Bool
  mut best : Bytes
  mut chosen : Candidate?
}

///|
fn Search::charge(self : Search, cost : Int64) -> Bool {
  if self.candidates.length() >= self.options.max_candidates ||
    cost > self.remaining {
    self.incomplete = true
    return false
  }
  self.remaining -= cost
  true
}

///|
fn Search::trial(
  self : Search,
  encoding : Encoding,
  filter : Filter,
  level : Int32,
) -> Bool {
  let rows = (encoding.stride + 1).to_int64() *
    self.image.header.height.to_int64()
  let filter_passes = if filter == Adaptive { 5L } else { 1L }
  let compression_cost = if level >= 7 { 5L } else { 3L }
  let pixel_cost = self.image.header.width.to_int64() *
    self.image.header.height.to_int64()
  if !self.charge(rows * (filter_passes + compression_cost + 2L) + pixel_cost) {
    return false
  }
  let filtered = filter_rows(encoding, self.image.header.height, filter)
  let compressed = @zlib.compress(filtered[:], strategy=Standard(level~))
  let size = candidate_size(self.image, encoding, compressed.length())
  let mut verified = false
  if size < self.best.length() {
    let bytes = assemble(self.image, encoding, compressed, size)
    if bytes.length() == size &&
      candidate_matches(self.image, bytes, encoding, self.options.limits) {
      verified = true
      self.best = bytes
    }
  }
  let candidate = {
    representation: if encoding.is_palette_rewrite {
      Indexed
    } else {
      Source
    },
    depth: encoding.depth,
    filter,
    level,
    palette_order: encoding.palette_order,
    bytes: size,
    verified,
  }
  self.candidates.push(candidate)
  if verified {
    self.chosen = Some(candidate)
  }
  true
}

///|
fn Search::run(self : Search) -> Unit {
  let source = source_encoding(self.image)
  let first = self.options.levels[0]
  if !self.trial(source, Adaptive, first) {
    return
  }
  let palettes : Array[Encoding] = []
  if self.options.allow_palette &&
    self.options.palette_orders.length() > 0 &&
    permits_palette(self.image) {
    let pixels = self.image.header.width.to_int64() *
      self.image.header.height.to_int64()
    if !self.charge(pixels * 3L) {
      return
    }
    if collect_palette_stats(self.image) is Some(stats) {
      for order in self.options.palette_orders {
        let candidate = build_palette_encoding(self.image, stats, order)
        let dup_source = self.image.header.color == 3 &&
          candidate.depth == self.image.header.depth &&
          candidate.palette[:].equal_to_bytes(self.image.palette.to_owned()) &&
          candidate.alpha[:].equal_to_bytes(self.image.transparency.to_owned()) &&
          candidate.rows == self.image.rows
        let dup_prev = palettes
          .iter()
          .any(fn(existing) { same_encoding_layout(existing, candidate) })
        if !dup_source && !dup_prev {
          palettes.push(candidate)
        }
      }
    }
  }
  let filters : Array[Filter] = [Adaptive, NoneFilter, Sub, Up, Average, Paeth]
  for level_index, level in self.options.levels {
    for filter in filters {
      if (level_index != 0 || filter != Adaptive) &&
        !self.trial(source, filter, level) {
        return
      }
      for indexed in palettes {
        if !self.trial(indexed, filter, level) {
          return
        }
      }
    }
  }
}

///|
/// Optimize a static, non-interlaced PNG (8-bit grayscale, grayscale-alpha,
/// RGB, RGBA, or 1/2/4/8-bit indexed) within the supplied limits and budget.
/// A same-size candidate never replaces the input or an earlier candidate.
pub fn optimize_png(input : Bytes, options : Options) -> Outcome raise PngError {
  if options.max_candidates < 0 ||
    options.max_candidates > 256 ||
    options.max_work < 0L ||
    options.levels.length() == 0 ||
    options.levels.length() > 9 ||
    options.palette_orders.length() > 3 ||
    !options.levels.iter().all(fn(level) { level >= 1 && level <= 9 }) {
    raise InvalidOptions(
      "invalid candidate count, work limit, palette orders or DEFLATE levels",
    )
  }
  let image = decode_png(input, options.limits)
  let search = {
    options,
    image,
    candidates: [],
    remaining: options.max_work,
    incomplete: false,
    best: input,
    chosen: None,
  }
  if !image.blocks_rewrite {
    search.run()
  }
  let status = if search.chosen is Some(_) { Optimized } else { Unchanged }
  let reason = if status == Optimized {
    Smaller
  } else if image.blocks_rewrite {
    MetadataPolicy
  } else if search.incomplete {
    BudgetExhausted
  } else {
    NoSavings
  }
  {
    bytes: search.best,
    report: {
      schema_version: 2,
      status,
      reason,
      input_bytes: input.length(),
      output_bytes: search.best.length(),
      search_incomplete: search.incomplete,
      work_used: options.max_work - search.remaining,
      chosen: search.chosen,
      candidates: search.candidates,
    },
  }
}
