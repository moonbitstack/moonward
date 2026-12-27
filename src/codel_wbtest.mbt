// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "Codel only drops after standing delay exceeds target for interval" {
  let c = Codel::new(
    config=CodelConfig::resolve(
      target=@moondate.Span::new(millis=5L),
      interval=@moondate.Span::new(millis=100L),
    ),
  )
  let high = @moondate.Span::new(millis=20L)
  let low = @moondate.Span::new(millis=1L)
  // First high sample starts timer, does not drop.
  assert_false(c.should_drop(high, 0L))
  assert_false(c.should_drop(high, 50_000_000L))
  // Brief dip resets timer.
  assert_false(c.should_drop(low, 60_000_000L))
  assert_false(c.should_drop(high, 100_000_000L))
  assert_false(c.should_drop(high, 150_000_000L))
  // Sustained over 100 ms -> enters dropping mode.
  assert_true(c.should_drop(high, 200_000_000L))
  assert_true(c.is_dropping())
  // Drop clears once sojourn drops below target.
  assert_false(c.should_drop(low, 210_000_000L))
  assert_false(c.is_dropping())
}
