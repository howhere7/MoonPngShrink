///|
#borrow(path)
extern "C" fn read_input(path : Bytes, limit : Int32) -> Bytes = "shrink_read_input"

///|
#borrow(path, data)
extern "C" fn commit_output(path : Bytes, data : Bytes) -> Int32 = "shrink_commit_output"

///|
extern "C" fn monotonic_ms() -> UInt64 = "shrink_monotonic_ms"

///|
const HELP = "Usage: moonpngshrink [--max-candidates N] [--max-work N] [--no-palette] [--] INPUT.png OUTPUT.png"

///|
fn die(code : Int32, reason : String, detail : String) -> Unit {
  println(
    Json::object(
      Map([
        ("schema_version", @json.to_json(1)),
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
fn parse_cli(args : Array[String]) -> (@shrink.Options, Array[String]) raise {
  let mut options = @shrink.Options::default()
  let files = []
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
      "--no-palette" => options = { ..options, allow_palette: false, }
      "--max-candidates" | "--max-work" => {
        if index == args.length() {
          fail("missing value for \{flag}")
        }
        let value = args[index]
        index += 1
        if flag == "--max-candidates" {
          let count = @string.parse_int(value)
          options = { ..options, max_candidates: count, }
        } else {
          let work = @string.parse_int64(value)
          options = { ..options, max_work: work, }
        }
      }
      _ if flag.has_prefix("-") => fail("unknown option \{flag}")
      _ => files.push(flag)
    }
  }
  if files.length() != 2 {
    fail(HELP)
  }
  (options, files)
}

///|
fn main {
  let (options, files) = parse_cli(@env.args()) catch {
    error => {
      die(2, "invalid_options", "\{error}")
      return
    }
  }
  let start = monotonic_ms()
  let read = read_input(path_bytes(files[0]), options.limits.max_input_bytes)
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
  let outcome = @shrink.optimize_png(read[1:].to_owned(), options) catch {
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
  match commit_output(path_bytes(files[1]), outcome.bytes) {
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
  let status = if report.status == Optimized {
    "optimized"
  } else {
    "unchanged"
  }
  let reason = match report.reason {
    Smaller => "smaller"
    NoSavings => "no_savings"
    BudgetExhausted => "budget_exhausted"
    MetadataPolicy => "metadata_policy"
  }
  println(
    Json::object(
      Map([
        ("schema_version", @json.to_json(report.schema_version)),
        ("status", @json.to_json(status)),
        ("reason", @json.to_json(reason)),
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
