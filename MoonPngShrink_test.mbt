///|
test "api preserves a valid original when candidate budget is zero" {
  let source = b"\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x02\x00\x00\x00\x90\x77\x53\xde\x00\x00\x00\x0cIDAT\x78\x9c\x63\x60\x64\x62\x06\x00\x00\x0e\x00\x07\xd7\x6f\xe4\x78\x00\x00\x00\x00IEND\xae\x42\x60\x82"
  let result = @moonpngshrink.optimize_png(source, {
    ..@moonpngshrink.Options::default(),
    max_candidates: 0,
  })
  assert_eq(result.bytes, source)
  assert_eq(result.report.reason, BudgetExhausted)
  assert_eq(result.report.schema_version, 2)
}

///|
test "api reports invalid input separately from a successful fallback" {
  let result : Result[@moonpngshrink.Outcome, @moonpngshrink.PngError] = Ok(
    @moonpngshrink.optimize_png(b"", @moonpngshrink.Options::default()),
  ) catch {
    error => Err(error)
  }
  assert_true(result is Err(InvalidPng(_)))
}

///|
test "api exposes fast default and deep presets with monotonic budgets" {
  let fast = @moonpngshrink.Options::fast()
  let def = @moonpngshrink.Options::default()
  let deep = @moonpngshrink.Options::deep()
  assert_true(fast.max_candidates < def.max_candidates)
  assert_true(def.max_candidates < deep.max_candidates)
  assert_true(fast.max_work < def.max_work)
  assert_true(def.max_work < deep.max_work)
}

///|
test "api runs fast and deep presets on a valid PNG" {
  let source = b"\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x02\x00\x00\x00\x90\x77\x53\xde\x00\x00\x00\x0cIDAT\x78\x9c\x63\x60\x64\x62\x06\x00\x00\x0e\x00\x07\xd7\x6f\xe4\x78\x00\x00\x00\x00IEND\xae\x42\x60\x82"
  let fast = @moonpngshrink.optimize_png(source, @moonpngshrink.Options::fast())
  let deep = @moonpngshrink.optimize_png(source, @moonpngshrink.Options::deep())
  assert_eq(fast.bytes, source)
  assert_eq(deep.bytes, source)
  assert_eq(fast.report.status, Unchanged)
  assert_eq(deep.report.status, Unchanged)
}
