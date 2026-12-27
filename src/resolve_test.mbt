// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "Sre::resolve and Backoff::resolve honor @moonknob precedence" {
  let s1 = @moonward.Sre::resolve(k=2.5, size=20)
  assert_eq(s1.k, 2.5)
  assert_eq(s1.size, 20)
  let s2 = @moonward.Sre::resolve(base=s1, k=3.0, wins=Base)
  assert_eq(s2.k, 2.5)

  let b1 = @moonward.Backoff::resolve(attempts=5, factor=1.5)
  assert_eq(b1.attempts, 5)
  assert_eq(b1.factor, 1.5)
  let b2 = @moonward.Backoff::resolve(config=b1, attempts=9, wins=Base)
  assert_eq(b2.attempts, 5)

  let sh = @moonward.Shed::resolve(cpu=850, floor=0.2)
  assert_eq(sh.cpu, 850)
  assert_eq(sh.floor, 0.2)
  let sh2 = @moonward.Shed::resolve(base=sh, cpu=700, wins=Base)
  assert_eq(sh2.cpu, 850)

  let ai = @moonward.Aimd::resolve(min=10, max=300)
  assert_eq(ai.min, 10)
  assert_eq(ai.max, 300)

  let vg = @moonward.Vegas::resolve(alpha=4, beta=8)
  assert_eq(vg.alpha, 4)
  assert_eq(vg.beta, 8)

  let gr = @moonward.Gradient::resolve(queue=6, window=400)
  assert_eq(gr.queue, 6)
  assert_eq(gr.window, 400)

  let mr = @moonward.MinRtt::resolve(probe=500, tolerance=1.8)
  assert_eq(mr.probe, 500)
  assert_eq(mr.tolerance, 1.8)
}

///|
test "Breaker::call and Backoff::retry autofill callsite loc" {
  let br = @moonward.Breaker::new()
  let v = br.call(fn() { 0L }, 0.5, fn() { 42 })
  assert_eq(v, 42)
  let b = @moonward.Backoff::new(attempts=2)
  let mut tries = 0
  let r = b.retry(
    fn(_) raise {
      tries += 1
      if tries == 1 {
        raise @moonward.Unavailable
      }
      7
    },
    fn(_) { Broken },
  )
  assert_eq(r, 7)
}
