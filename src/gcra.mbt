// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Outcome of one pure Generic Cell Rate Algorithm (`GCRA`) step.
#derive(Eq, Debug)
pub(all) struct GcraGrant {
  /// Whether the cell/request is conforming and admitted.
  granted : Bool
  /// Updated Theoretical Arrival Time (`TAT`) in nanoseconds to persist via CAS.
  tat : Int64
  /// Zero when granted; otherwise exact nanoseconds until conformance.
  retry_after : @moondate.Span
  /// Nanoseconds until full burst capacity is restored.
  reset_after : @moondate.Span
  /// Whole remaining permits immediately available after this step.
  remaining : Int32
}

///|
pub extend GcraGrant with Debug::{to_repr}

///|
pub extend GcraGrant with Eq::{not_equal, equal}

///|
/// Generic Cell Rate Algorithm (`GCRA`) leaky-bucket rate limiter backed by a
/// single `Int64` Theoretical Arrival Time (`TAT`) in nanoseconds.
///
/// Unlike floating-point token buckets, `GCRA` accumulates zero IEEE-754 drift
/// across billions of high-frequency calls and supports single-word lock-free
/// CAS sharing via [`Gcra::step`].
pub struct Gcra {
  emission : Int64
  burst : Int32
  delay_variation : Int64
  mut tat : Int64
}

///|
/// Construct a `Gcra` limiter admitting `burst` requests immediately and then
/// one request per `emission` interval.
///
/// # Parameters
/// - `emission` : spacing between steady-state requests (clamped to `>= 1 ns`)
/// - `burst` : maximum immediate burst size (clamped to `>= 1`)
/// - `now` : initial clock reading in nanoseconds
pub fn Gcra::new(
  emission : @moondate.Span,
  burst~ : Int32 = 1,
  now~ : Int64 = 0L,
) -> Gcra {
  let e = if emission.nanos < 1L { 1L } else { emission.nanos }
  let b = if burst < 1 { 1 } else { burst }
  let dv = e * b.to_int64()
  { emission: e, burst: b, delay_variation: dv, tat: now, }
}

///|
/// Construct a `Gcra` limiter from a target `rate` (events per second) and
/// `burst` capacity.
pub fn Gcra::per_second(
  rate : Int32,
  burst~ : Int32 = 0,
  now~ : Int64 = 0L,
) -> Gcra {
  let r = if rate < 1 { 1 } else { rate }
  let e = 1_000_000_000L / r.to_int64()
  let b = if burst > 0 { burst } else { r }
  Gcra::new({ nanos: e, }, burst=b, now~)
}

///|
/// Current Theoretical Arrival Time (`TAT`) in nanoseconds.
pub fn Gcra::tat(self : Gcra) -> Int64 {
  self.tat
}

///|
/// Pure `GCRA` transition against an explicit `tat` at `now` for `cost` permits.
///
/// Leaves `self` unchanged so distributed callers can execute a lock-free
/// compare-and-swap loop over a single `Int64`.
pub fn Gcra::step(
  self : Gcra,
  tat : Int64,
  now : Int64,
  cost~ : Int32 = 1,
) -> GcraGrant {
  let c = if cost < 0 { 0 } else { cost }
  let increment = self.emission * c.to_int64()
  let base = if tat > now { tat } else { now }
  let allow_at = base - self.delay_variation
  let new_tat = base + increment
  let granted = if c == 0 { true } else { now >= allow_at + increment }
  let next_tat = if granted && c > 0 { new_tat } else { base }
  let retry_ns = if granted {
    0L
  } else {
    let wait = allow_at + increment - now
    if wait > 0L {
      wait
    } else {
      0L
    }
  }
  let reset_ns = if next_tat > now { next_tat - now } else { 0L }
  let avail = self.delay_variation - reset_ns
  let remaining = if avail <= 0L {
    0
  } else {
    let n = avail / self.emission
    if n > self.burst.to_int64() {
      self.burst
    } else {
      n.to_int()
    }
  }
  {
    granted,
    tat: next_tat,
    retry_after: { nanos: retry_ns, },
    reset_after: { nanos: reset_ns, },
    remaining,
  }
}

///|
/// Consume `cost` permits at `now`, returning whether the request is admitted.
pub fn Gcra::take(self : Gcra, now : Int64, cost~ : Int32 = 1) -> Bool {
  let g = self.step(self.tat, now, cost~)
  self.tat = g.tat
  g.granted
}

///|
/// Wait duration until `cost` permits would be conforming, without consuming.
pub fn Gcra::next(
  self : Gcra,
  now : Int64,
  cost~ : Int32 = 1,
) -> @moondate.Span {
  self.step(self.tat, now, cost~).retry_after
}

///|
/// Return an IETF `RateLimit`-aligned snapshot of the limiter at `now`.
pub fn Gcra::snapshot(self : Gcra, now : Int64) -> QuotaSnapshot {
  let g = self.step(self.tat, now, cost=0)
  let retry_after = if g.remaining >= 1 {
    @moondate.Span::new()
  } else {
    self.next(now)
  }
  {
    limit: self.burst,
    remaining: g.remaining,
    reset_after: g.reset_after,
    retry_after,
  }
}
