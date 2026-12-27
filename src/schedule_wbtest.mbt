// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
fn same_trace(
  a : Schedule[Unit, Int32],
  b : Schedule[Unit, Int32],
  steps~ : Int32 = 6,
) -> Bool {
  let ra = a.start(now=0L)
  let rb = b.start(now=0L)
  let mut now = 0L
  for i = 0; i < steps; i = i + 1 {
    let da = ra.next((), now~, random=0.5)
    let db = rb.next((), now~, random=0.5)
    if da.cont != db.cont || (da.cont && da.delay != db.delay) {
      return false
    }
    now = now + 50_000_000L
  }
  true
}

///|
test "schedule backoff parity and constructors" {
  let bo = backoff
  let expected = bo.schedule(randoms=[0.25, 0.75])
  let sched = bo.to_schedule()
  let got = sched.delays([(), (), ()], randoms=[0.25, 0.75])
  assert_eq(got, expected)

  let fib = Schedule::fibonacci(
    @moondate.Span::new(millis=10L),
    cap=@moondate.Span::new(millis=35L),
  )
  let fd = fib.delays([(), (), (), (), ()])
  assert_eq(fd.map(fn(s) { s.nanos }), [
    10_000_000L, 10_000_000L, 20_000_000L, 30_000_000L, 35_000_000L,
  ])

  let exp = Schedule::exponential(
    @moondate.Span::new(millis=100L),
    factor=2.0,
    cap=@moondate.Span::new(millis=300L),
  )
  let ed = exp.delays([(), (), (), ()])
  assert_eq(ed.map(fn(s) { s.nanos }), [
    100_000_000L, 200_000_000L, 300_000_000L, 300_000_000L,
  ])
}

///|
test "schedule intersection and union distributive lattice laws" {
  let s1 = Schedule::recurs(2) &
    Schedule::spaced(@moondate.Span::new(millis=100L))
  let s2 = Schedule::recurs(4) &
    Schedule::spaced(@moondate.Span::new(millis=250L))
  let s3 = Schedule::recurs(3) &
    Schedule::spaced(@moondate.Span::new(millis=150L))

  // Idempotence, commutativity, associativity
  assert_true(same_trace(s1 & s1, s1))
  assert_true(same_trace(s1 | s1, s1))
  assert_true(same_trace(s1 & s2, s2 & s1))
  assert_true(same_trace(s1 | s2, s2 | s1))
  assert_true(same_trace(s1 & s2 & s3, s1 & (s2 & s3)))
  assert_true(same_trace(s1 | s2 | s3, s1 | (s2 | s3)))

  // Distributivity
  assert_true(same_trace(s1 & (s2 | s3), (s1 & s2) | (s1 & s3)))
  assert_true(same_trace(s1 | (s2 & s3), (s1 | s2) & (s1 | s3)))

  // Absorption
  assert_true(same_trace(s1 & (s1 | s2), s1))
  assert_true(same_trace(s1 | (s1 & s2), s1))

  // Concrete delay assertions for `&` (max) and `|` (min)
  assert_eq((s1 & s2).delays([(), (), (), ()]).length(), 2)
  assert_eq((s1 & s2).delays([(), ()]).map(fn(s) { s.nanos }), [
    250_000_000L, 250_000_000L,
  ])
  assert_eq((s1 | s2).delays([(), (), ()]).map(fn(s) { s.nanos }), [
    100_000_000L, 100_000_000L, 250_000_000L,
  ])
}

///|
test "schedule then, while_input, max_elapsed, jittered, map, and deadline" {
  let seq = (Schedule::recurs(2) &
  Schedule::spaced(@moondate.Span::new(millis=50L))).then(
    Schedule::recurs(2) & Schedule::spaced(@moondate.Span::new(millis=200L)),
  )
  assert_eq(seq.delays([(), (), (), (), ()]).map(fn(s) { s.nanos }), [
    50_000_000L, 50_000_000L, 200_000_000L, 200_000_000L,
  ])

  let gated = Schedule::spaced(@moondate.Span::new(millis=10L)).while_input(fn(
    code : Int32,
  ) {
    code >= 500
  })
  assert_eq(gated.delays([503, 502, 400, 503]).length(), 2)

  let bounded = Schedule::spaced(@moondate.Span::new(millis=40L)).max_elapsed(
    @moondate.Span::new(millis=100L),
  )
  assert_eq(bounded.delays([(), (), (), ()]).length(), 3)

  let j = Schedule::spaced(@moondate.Span::new(millis=100L))
    .jittered(Spread(0.2))
    .map(fn(n) { n * 10 })
  let jr = j.start()
  let d0 = jr.next((), random=0.5)
  assert_true(d0.cont)
  assert_eq(d0.delay.nanos, 100_000_000L)
  assert_eq(d0.output, 0)
  let d1 = jr.next((), random=0.5)
  assert_true(d1.cont)
  assert_eq(d1.output, 10)

  let dl = Deadline::start(@moondate.Span::new(millis=100L), 0L).to_schedule()
  let dr = dl.start()
  assert_true(dr.next((), now=50_000_000L).cont)
  assert_false(dr.next((), now=100_000_000L).cont)
}

///|
test "schedule fixed, fold, and modify_delay" {
  let fx = Schedule::fixed(@moondate.Span::new(millis=100L)).start(now=0L)
  assert_eq(fx.next((), now=30_000_000L).delay.nanos, 70_000_000L)
  assert_eq(fx.next((), now=100_000_000L).delay.nanos, 100_000_000L)

  let folded = Schedule::recurs(3).fold(0, fn(acc, n) { acc + n + 1 }).start()
  assert_eq(folded.next(()).output, 1)
  assert_eq(folded.next(()).output, 3)
  assert_eq(folded.next(()).output, 6)

  let mod_sched = Schedule::spaced(@moondate.Span::new(millis=10L))
    .modify_delay(fn(cls : ErrorClass, d) {
      if cls is Exceeded {
        { nanos: d.nanos * 3L, }
      } else {
        d
      }
    })
    .start()
  assert_eq(mod_sched.next(Broken).delay.nanos, 10_000_000L)
  assert_eq(mod_sched.next(Exceeded).delay.nanos, 30_000_000L)
}
