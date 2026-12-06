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
