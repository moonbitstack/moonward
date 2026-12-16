// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "bench Breaker::allow" (b : @bench.T) {
  let br = @moonward.Breaker::new()
  b.bench(fn() { b.keep(br.allow(1_000_000L, 0.5)) })
}

///|
test "bench Bucket::acquire" (b : @bench.T) {
  let bk = @moonward.Bucket::new(1000.0, burst=10000.0)
  b.bench(fn() { b.keep(bk.acquire(0L)) })
}

///|
test "bench Backoff::delay" (b : @bench.T) {
  let bo = @moonward.Backoff::new()
  b.bench(fn() { b.keep(bo.delay(2, random=0.5)) })
}
