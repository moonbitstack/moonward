// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "StateBreaker transitions Closed -> Open -> HalfOpen -> Closed" {
  let events : Array[String] = []
  let cfg = StateBreakerConfig::resolve(
    failure_rate=0.5,
    min_calls=4,
    window_size=4,
    open_wait=@moondate.Span::new(seconds=10L),
    half_open_permits=2,
  )
  let br = StateBreaker::new(config=cfg, on_transition=fn(a, b) {
    events.push("\{a}->\{b}")
  })
  assert_eq(br.state(0L), Closed)
  let fast = @moondate.Span::new(millis=10L)
  br.record(1L, fast, false)
  br.record(2L, fast, false)
  br.record(3L, fast, true)
  assert_eq(br.state(3L), Closed)
  br.record(4L, fast, true)
  assert_eq(br.state(4L), Open)
  assert_false(br.allow(5_000_000_000L))
  // Cooldown elapsed -> HalfOpen, allow exactly 2 probes.
  let t_open = 4L + 10_000_000_000L
  assert_eq(br.state(t_open), HalfOpen)
  assert_true(br.allow(t_open))
  assert_true(br.allow(t_open))
  assert_false(br.allow(t_open))
  // One probe passes, one fails -> back to Open.
  br.record(t_open + 1L, fast, false)
  br.record(t_open + 2L, fast, true)
  assert_eq(br.state(t_open + 2L), Open)
  // Second cooldown -> both probes pass -> Closed.
  let t_open2 = t_open + 2L + 10_000_000_000L
  assert_true(br.allow(t_open2))
  assert_true(br.allow(t_open2))
  br.record(t_open2 + 1L, fast, false)
  br.record(t_open2 + 2L, fast, false)
  assert_eq(br.state(t_open2 + 2L), Closed)
  assert_eq(events.length(), 5)
}

///|
test "StateBreaker trips on slow call rate and ignores Refused/Exceeded" {
  let cfg = StateBreakerConfig::resolve(
    failure_rate=1.0,
    slow_call_rate=0.5,
    slow_call_duration=@moondate.Span::new(millis=100L),
    min_calls=4,
    window_size=4,
    open_wait=@moondate.Span::new(seconds=5L),
    half_open_permits=1,
  )
  let br = StateBreaker::new(config=cfg)
  let fast = @moondate.Span::new(millis=10L)
  let slow = @moondate.Span::new(millis=200L)
  br.record_class(1L, fast, Refused)
  br.record_class(2L, fast, Exceeded)
  assert_eq(br.state(2L), Closed)
  br.record(3L, slow, false)
  br.record(4L, slow, false)
  assert_eq(br.state(4L), Open)
}
