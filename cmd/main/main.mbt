///|
#borrow(path)
extern "C" fn read_input(path : Bytes, limit : Int32) -> Bytes = "shrink_read_input"

///|
#borrow(path, data)
extern "C" fn commit_output(path : Bytes, data : Bytes) -> Int32 = "shrink_commit_output"

///|
#borrow(path)
extern "C" fn list_pngs(path : Bytes) -> Bytes = "shrink_list_pngs"

///|
#borrow(path)
extern "C" fn ensure_dir(path : Bytes) -> Int32 = "shrink_ensure_dir"

///|
#borrow(path)
extern "C" fn path_exists(path : Bytes) -> Int32 = "shrink_path_exists"

///|
#borrow(a, b)
extern "C" fn is_same_or_nested(a : Bytes, b : Bytes) -> Int32 = "shrink_is_same_or_nested"

///|
extern "C" fn monotonic_ms() -> UInt64 = "shrink_monotonic_ms"

///|
const HELP = "Usage: moonpngshrink [--batch] [--preset fast|default|deep] [--max-candidates N] [--max-work N] [--no-palette] [--report REPORT.json] [--] INPUT OUTPUT"

///|
priv struct CliConfig {
  batch : Bool
  preset : String
  options : @shrink.Options
  report_path : String?
  input : String
  output : String
}

///|
fn die(code : Int32, reason : String, detail : String) -> Unit {
  println(
    Json::object(
      Map([
        ("schema_version", @json.to_json(2)),
        ("status", @json.to_json("error")),
        ("reason", @json.to_json(reason)),
        ("detail", @json.to_json(detail)),
      ]),
    ).stringify(),
  )
  @env.exit(code)
}

///|
fn path_bytes(path : String) -> Bytes {
  @utf8.encode((path + "\u{0}")[:])
}

///|
fn join_path(base : String, rel : String) -> String {
  if base.has_suffix("/") || base.has_suffix("\\") {
    base + rel
  } else {
    base + "/" + rel
  }
}

///|
fn parent_dir(path : String) -> String? {
  // Slicing uses UTF-16 offsets, which may differ from character indices.
  let last_sep = path
    .rev_find("/")
    .unwrap_or(-1)
    .max(path.rev_find("\\").unwrap_or(-1))
  if last_sep <= 0 {
    None
  } else {
    Some(path[:last_sep].to_owned())
  }
}

///|
fn is_safe_relative(rel : String) -> Bool {
  if rel.length() == 0 || rel.has_prefix("/") || rel.has_prefix("\\") {
    return false
  }
  for part in rel.split("/") {
    let seg = part.to_owned()
    if seg == ".." || seg == "." || seg.length() == 0 {
      return false
    }
  }
  true
}

///|
fn parse_cli(args : Array[String]) -> CliConfig raise {
  let mut batch = false
  let mut preset = "default"
  let mut options = @shrink.Options::default()
  let mut max_candidates_override : Int32? = None
  let mut max_work_override : Int64? = None
  let mut no_palette = false
  let mut report_path : String? = None
  let files : Array[String] = []
  let mut index = 1
  let mut positional_only = false
  while index < args.length() {
    let flag = args[index]
    index += 1
    if positional_only {
      files.push(flag)
      continue
    }
    match flag {
      "--" => positional_only = true
      "--help" | "-h" => {
        println(HELP)
        @env.exit(0)
      }
      "--batch" => batch = true
      "--no-palette" => no_palette = true
      "--preset" => {
        if index == args.length() {
          fail("missing value for --preset")
        }
        let value = args[index]
        index += 1
        preset = value
        options = match value {
          "fast" => @shrink.Options::fast()
          "default" => @shrink.Options::default()
          "deep" => @shrink.Options::deep()
          _ => fail("unknown preset \{value} (expected fast, default, or deep)")
        }
      }
      "--report" => {
        if index == args.length() {
          fail("missing value for --report")
        }
        report_path = Some(args[index])
        index += 1
      }
      "--max-candidates" | "--max-work" => {
        if index == args.length() {
          fail("missing value for \{flag}")
        }
        let value = args[index]
        index += 1
        if flag == "--max-candidates" {
          max_candidates_override = Some(@string.parse_int(value))
        } else {
          max_work_override = Some(@string.parse_int64(value))
        }
      }
      _ if flag.has_prefix("-") => fail("unknown option \{flag}")
      _ => files.push(flag)
    }
  }
  if max_candidates_override is Some(count) {
    options = { ..options, max_candidates: count, }
  }
  if max_work_override is Some(work) {
    options = { ..options, max_work: work, }
  }
  if no_palette {
    options = { ..options, allow_palette: false, }
  }
  if files.length() != 2 {
    fail(HELP)
  }
  if !batch && report_path is Some(_) {
    fail("--report is only supported with --batch")
  }
  if options.max_candidates < 0 ||
    options.max_candidates > 256 ||
    options.max_work < 0L {
    fail("expected --max-candidates in 0..256 and --max-work >= 0")
  }
  { batch, preset, options, report_path, input: files[0], output: files[1], }
}

///|
fn budget_json(options : @shrink.Options) -> Json {
  Json::object(
    Map([
      ("max_candidates", @json.to_json(options.max_candidates)),
      ("max_work", @json.to_json(options.max_work)),
      ("allow_palette", @json.to_json(options.allow_palette)),
    ]),
  )
}

///|
fn status_str(status : @shrink.Status) -> String {
  if status == Optimized {
    "optimized"
  } else {
    "unchanged"
  }
}

///|
fn reason_str(reason : @shrink.Reason) -> String {
  match reason {
    Smaller => "smaller"
    NoSavings => "no_savings"
    BudgetExhausted => "budget_exhausted"
    MetadataPolicy => "metadata_policy"
  }
}

///|
fn run_single(config : CliConfig) -> Unit {
  let start = monotonic_ms()
  let read = read_input(
    path_bytes(config.input),
    config.options.limits.max_input_bytes,
  )
  match read[0] {
    1 => {
      die(5, "read_error", "cannot read the input as a regular file")
      return
    }
    2 => {
      die(4, "resource_limit", "input byte size")
      return
    }
    _ => ()
  }
  let outcome = @shrink.optimize_png(read[1:].to_owned(), config.options) catch {
    error => {
      let code = match error {
        InvalidPng(_) => 3
        InvalidOptions(_) => 2
        _ => 4
      }
      die(code, error.code(), error.detail())
      return
    }
  }
  match commit_output(path_bytes(config.output), outcome.bytes) {
    0 => ()
    2 => {
      die(5, "output_exists", "output path already exists")
      return
    }
    _ => {
      die(5, "write_error", "could not atomically publish output")
      return
    }
  }
  let report = outcome.report
  println(
    Json::object(
      Map([
        ("schema_version", @json.to_json(report.schema_version)),
        ("preset", @json.to_json(config.preset)),
        ("budget", budget_json(config.options)),
        ("status", @json.to_json(status_str(report.status))),
        ("reason", @json.to_json(reason_str(report.reason))),
        ("input_bytes", @json.to_json(report.input_bytes)),
        ("output_bytes", @json.to_json(report.output_bytes)),
        ("elapsed_ms", @json.to_json(monotonic_ms() - start)),
        ("search_incomplete", @json.to_json(report.search_incomplete)),
        ("work_used", @json.to_json(report.work_used)),
        ("chosen", @json.to_json(report.chosen)),
        ("candidates", @json.to_json(report.candidates)),
      ]),
    ).stringify(),
  )
}

///|
fn run_batch(config : CliConfig) -> Unit {
  let batch_start = monotonic_ms()
  if is_same_or_nested(path_bytes(config.input), path_bytes(config.output)) != 0 {
    die(
      5, "invalid_output_dir", "input and output directories must not overlap",
    )
    return
  }
  let listed = list_pngs(path_bytes(config.input))
  if listed.length() == 0 || listed[0] != 0 {
    die(5, "read_error", "cannot list PNG files in input directory")
    return
  }
  if config.report_path is Some(path) {
    if path_exists(path_bytes(path)) != 0 {
      die(5, "output_exists", "report path already exists")
      return
    }
    if path.is_empty() ||
      path.has_suffix("/") ||
      path.has_suffix("\\") ||
      path.to_lower().has_suffix(".png") ||
      is_same_or_nested(path_bytes(config.input), path_bytes(path)) != 0 {
      die(
        5, "invalid_report_path", "use a non-PNG report path outside the input tree",
      )
      return
    }
    if parent_dir(path) is Some(dir) && ensure_dir(path_bytes(dir)) != 0 {
      die(5, "write_error", "cannot create report directory")
      return
    }
  }
  if ensure_dir(path_bytes(config.output)) != 0 {
    die(5, "write_error", "cannot create output directory")
    return
  }
  let text = @utf8.decode(listed[1:]) catch {
    _ => {
      die(5, "read_error", "invalid UTF-8 path in input directory")
      return
    }
  }
  let rel_paths : Array[String] = []
  for line in text.split("\u{0}") {
    let s = line.to_owned()
    if s.length() > 0 {
      rel_paths.push(s)
    }
  }
  // Default String ordering is length-first. Manifests use lexical paths.
  rel_paths.sort_by(String::lexical_compare)
  let entries : Array[Json] = []
  let mut optimized_count = 0
  let mut unchanged_count = 0
  let mut skipped_count = 0
  let mut error_count = 0
  let mut total_input_bytes = 0L
  let mut total_output_bytes = 0L
  for rel in rel_paths {
    let file_start = monotonic_ms()
    if !is_safe_relative(rel) {
      error_count += 1
      entries.push(
        Json::object(
          Map([
            ("path", @json.to_json(rel)),
            ("status", @json.to_json("error")),
            ("reason", @json.to_json("invalid_path")),
            ("detail", @json.to_json("unsafe relative path")),
            ("elapsed_ms", @json.to_json(monotonic_ms() - file_start)),
          ]),
        ),
      )
      continue
    }
    let src_path = join_path(config.input, rel)
    let dst_path = join_path(config.output, rel)
    let read = read_input(
      path_bytes(src_path),
      config.options.limits.max_input_bytes,
    )
    match read[0] {
      1 => {
        error_count += 1
        entries.push(
          Json::object(
            Map([
              ("path", @json.to_json(rel)),
              ("status", @json.to_json("error")),
              ("reason", @json.to_json("read_error")),
              (
                "detail",
                @json.to_json("cannot read the input as a regular file"),
              ),
              ("elapsed_ms", @json.to_json(monotonic_ms() - file_start)),
            ]),
          ),
        )
        continue
      }
      2 => {
        error_count += 1
        entries.push(
          Json::object(
            Map([
              ("path", @json.to_json(rel)),
              ("status", @json.to_json("error")),
              ("reason", @json.to_json("resource_limit")),
              ("detail", @json.to_json("input byte size")),
              ("elapsed_ms", @json.to_json(monotonic_ms() - file_start)),
            ]),
          ),
        )
        continue
      }
      _ => ()
    }
    let outcome = @shrink.optimize_png(read[1:].to_owned(), config.options) catch {
      error => {
        error_count += 1
        entries.push(
          Json::object(
            Map([
              ("path", @json.to_json(rel)),
              ("status", @json.to_json("error")),
              ("reason", @json.to_json(error.code())),
              ("detail", @json.to_json(error.detail())),
              ("elapsed_ms", @json.to_json(monotonic_ms() - file_start)),
            ]),
          ),
        )
        continue
      }
    }
    if parent_dir(dst_path) is Some(dir) {
      if ensure_dir(path_bytes(dir)) != 0 {
        error_count += 1
        entries.push(
          Json::object(
            Map([
              ("path", @json.to_json(rel)),
              ("status", @json.to_json("error")),
              ("reason", @json.to_json("write_error")),
              ("detail", @json.to_json("cannot create output subdirectory")),
              ("elapsed_ms", @json.to_json(monotonic_ms() - file_start)),
            ]),
          ),
        )
        continue
      }
    }
    match commit_output(path_bytes(dst_path), outcome.bytes) {
      0 => {
        let rep = outcome.report
        if rep.status == Optimized {
          optimized_count += 1
        } else {
          unchanged_count += 1
        }
        total_input_bytes += rep.input_bytes.to_int64()
        total_output_bytes += rep.output_bytes.to_int64()
        entries.push(
          Json::object(
            Map([
              ("path", @json.to_json(rel)),
              ("status", @json.to_json(status_str(rep.status))),
              ("reason", @json.to_json(reason_str(rep.reason))),
              ("input_bytes", @json.to_json(rep.input_bytes)),
              ("output_bytes", @json.to_json(rep.output_bytes)),
              ("saved_bytes", @json.to_json(rep.input_bytes - rep.output_bytes)),
              ("elapsed_ms", @json.to_json(monotonic_ms() - file_start)),
              ("search_incomplete", @json.to_json(rep.search_incomplete)),
              ("work_used", @json.to_json(rep.work_used)),
              ("chosen", @json.to_json(rep.chosen)),
            ]),
          ),
        )
      }
      2 => {
        skipped_count += 1
        entries.push(
          Json::object(
            Map([
              ("path", @json.to_json(rel)),
              ("status", @json.to_json("skipped")),
              ("reason", @json.to_json("output_exists")),
              ("detail", @json.to_json("output path already exists")),
              ("elapsed_ms", @json.to_json(monotonic_ms() - file_start)),
            ]),
          ),
        )
      }
      _ => {
        error_count += 1
        entries.push(
          Json::object(
            Map([
              ("path", @json.to_json(rel)),
              ("status", @json.to_json("error")),
              ("reason", @json.to_json("write_error")),
              ("detail", @json.to_json("could not atomically publish output")),
              ("elapsed_ms", @json.to_json(monotonic_ms() - file_start)),
            ]),
          ),
        )
      }
    }
  }
  let summary = Json::object(
    Map([
      ("schema_version", @json.to_json(2)),
      ("mode", @json.to_json("batch")),
      ("preset", @json.to_json(config.preset)),
      ("budget", budget_json(config.options)),
      ("input_dir", @json.to_json(config.input)),
      ("output_dir", @json.to_json(config.output)),
      ("total_files", @json.to_json(rel_paths.length())),
      ("optimized_count", @json.to_json(optimized_count)),
      ("unchanged_count", @json.to_json(unchanged_count)),
      ("skipped_count", @json.to_json(skipped_count)),
      ("error_count", @json.to_json(error_count)),
      ("total_input_bytes", Json::number(total_input_bytes.to_double())),
      ("total_output_bytes", Json::number(total_output_bytes.to_double())),
      (
        "total_saved_bytes",
        Json::number((total_input_bytes - total_output_bytes).to_double()),
      ),
      ("elapsed_ms", @json.to_json(monotonic_ms() - batch_start)),
      ("files", Json::array(entries)),
    ]),
  ).stringify()
  if config.report_path is Some(rpath) {
    let bytes = @utf8.encode((summary + "\n")[:])
    match commit_output(path_bytes(rpath), bytes) {
      0 => ()
      2 => {
        die(5, "output_exists", "report path already exists")
        return
      }
      _ => {
        die(5, "write_error", "could not atomically publish report")
        return
      }
    }
  }
  println(summary)
  if error_count > 0 || skipped_count > 0 {
    @env.exit(1)
  }
}

///|
fn main {
  let config = parse_cli(@env.args()) catch {
    error => {
      die(2, "invalid_options", "\{error}")
      return
    }
  }
  if config.batch {
    run_batch(config)
  } else {
    run_single(config)
  }
}
