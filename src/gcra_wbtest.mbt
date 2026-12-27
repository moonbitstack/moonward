// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "Gcra enforces burst, exact nanosecond recovery, and pure CAS step" {
  let g = Gcra::new(@moondate.Span::new(millis=100L), burst=3, now=0L)
  assert_true(g.take(0L))
  assert_true(g.take(0L))
  assert_true(g.take(0L))
  assert_false(g.take(0L))
  // Exact 100 ms wait for next permit.
  assert_eq(g.next(0L).nanos, 100_000_000L)
  let snap = g.snapshot(0L)
  assert_eq(snap.limit, 3)
  assert_eq(snap.remaining, 0)
  assert_eq(snap.retry_after.nanos, 100_000_000L)
  // At 99,999,999 ns still rejected; at 100,000,000 ns admitted.
  assert_false(g.take(99_999_999L))
  assert_true(g.take(100_000_000L))
  // Pure step leaves limiter unchanged.
  let saved_tat = g.tat()
  let res = g.step(saved_tat, 100_000_000L)
  assert_false(res.granted)
  assert_eq(g.tat(), saved_tat)
}

///|
test "Gcra implements Permit inside Chained rollback" {
  let gcra = Gcra::new(@moondate.Span::new(seconds=1L), burst=1, now=0L)
  let gate = Gate::new(0)
  let deny = Gate::new(1)
  assert_true(deny.enter())
  let chain = Chained::new([
    (gcra : &Permit),
    (gate : &Permit),
    (deny : &Permit),
  ])
  assert_false(chain.acquire(0L))
  // Rollback restored GCRA permit.
  assert_true(gcra.take(0L))
}

///|
test "Bucket, Sliding, Period emit QuotaSnapshot" {
  let b = Bucket::new(10.0, burst=5.0, now=0L)
  assert_true(b.take(0L))
  assert_eq(b.snapshot(0L).remaining, 4)
  assert_eq(b.snapshot(0L).limit, 5)
  let s = Sliding::new(2, @moondate.Span::new(seconds=10L))
  assert_true(s.take(0L))
  assert_eq(s.snapshot(0L).remaining, 1)
  let p = Period::new(2, @moondate.Span::new(seconds=10L))
  ignore(p.take(0L))
  assert_eq(p.snapshot(0L).remaining, 1)
}
