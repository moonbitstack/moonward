// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// One finished call, as a rule sees it.
#derive(Eq, Debug)
pub(all) struct Sample {
  /// How long the call took, in nanoseconds.
  rtt : Int64
  /// Calls in flight when this one started, itself included.
  flying : Int32
  /// Whether the call timed out or was refused further down, which every rule
  /// reads as load to back off from.
  dropped : Bool
}

///|
pub extend Sample with Debug::{to_repr}

///|
pub extend Sample with Eq::{not_equal, equal}

///|
/// How a concurrency limit moves as calls finish.
///
/// The four rules that ship are [`Rule`]'s variants. Implement this to bring your
/// own, and hand it to [`Limiter::custom`].
pub(open) trait Adapt {
  /// The most calls that may be in flight now.
  fn limit(Self) -> Int32
  /// Learn from one finished call.
  fn sample(Self, Sample) -> Unit
}

///|
/// Additive increase, multiplicative decrease: one more while the limit is being
/// used, a fixed share less on a drop or a call slower than the timeout.
///
/// The preset is [`aimd`]. Build another with [`Aimd::new`], or update one in
/// place with `{ ..aimd, max: 500 }`.
#derive(Eq, Debug)
pub(all) struct Aimd {
  /// The limit before any call has finished.
  initial : Int32
  /// The limit never goes under this.
  min : Int32
  /// The limit never goes over this.
  max : Int32
  /// The share of the limit kept after a drop.
  backoff : Double
  /// A call slower than this counts as a drop.
  timeout : @moondate.Span
}

///|
pub extend Aimd with Debug::{to_repr}

///|
pub extend Aimd with Eq::{not_equal, equal}

///|
/// The preset, the same numbers as Netflix concurrency-limits.
pub let aimd : Aimd = {
  initial: 20,
  min: 20,
  max: 200,
  backoff: 0.9,
  timeout: @moondate.Span::new(seconds=5L),
}

///|
/// A rule by name, every knob with the preset's value.
pub fn Aimd::new(
  initial~ : Int32 = aimd.initial,
  min~ : Int32 = aimd.min,
  max~ : Int32 = aimd.max,
  backoff~ : Double = aimd.backoff,
  timeout~ : @moondate.Span = aimd.timeout,
) -> Aimd {
  { initial, min, max, backoff, timeout, }
}

///|
/// Resolve a base `Aimd` policy against flat overrides using `@moonknob`.
#callsite(autofill(loc))
pub fn Aimd::resolve(
  base~ : Aimd = aimd,
  initial? : Int32,
  min? : Int32,
  max? : Int32,
  backoff? : Double,
  timeout? : @moondate.Span,
  wins~ : @moonknob.Wins = Extra,
  clash~ : @moonknob.OnClash[Aimd] = Ignore,
  loc~ : SourceLoc,
) -> Aimd {
  let names : Array[String] = []
  let pick = fn(name : String, over : Bool) -> Bool {
    if over {
      names.push(name)
      match wins {
        Extra => true
        Base => false
      }
    } else {
      false
    }
  }
  let next_initial = match initial {
    Some(v) if pick("initial", true) => v
    _ => base.initial
  }
  let next_min = match min {
    Some(v) if pick("min", true) => v
    _ => base.min
  }
  let next_max = match max {
    Some(v) if pick("max", true) => v
    _ => base.max
  }
  let next_backoff = match backoff {
    Some(v) if pick("backoff", true) => v
    _ => base.backoff
  }
  let next_timeout = match timeout {
    Some(v) if pick("timeout", true) => v
    _ => base.timeout
  }
  let merged : Aimd = {
    initial: next_initial,
    min: next_min,
    max: next_max,
    backoff: next_backoff,
    timeout: next_timeout,
  }
  clash.settle(base, merged, names, "Aimd::resolve: base and arguments", loc~)
}

///|
/// The rules that ship.
#derive(Eq, Debug)
pub(all) enum Rule {
  /// A limit that never moves.
  Fixed(Int32)
  Aimd(Aimd)
  Vegas(Vegas)
  Gradient(Gradient)
  MinRtt(MinRtt)
}

///|
pub extend Rule with Debug::{to_repr}

///|
pub extend Rule with Eq::{not_equal, equal}

///|
priv struct Still {
  limit : Int32
}

///|
impl Adapt for Still with fn limit(self) {
  self.limit
}

///|
impl Adapt for Still with fn sample(_, _) {

}

///|
priv struct AimdLimit {
  rule : Aimd
  mut limit : Int32
}

///|
impl Adapt for AimdLimit with fn limit(self) {
  self.limit
}

///|
impl Adapt for AimdLimit with fn sample(self, s) {
  let r = self.rule
  let next = if s.dropped || s.rtt > r.timeout.nanos {
    (self.limit.to_double() * r.backoff).to_int()
  } else if s.flying * 2 >= self.limit {
    self.limit + 1
  } else {
    self.limit
  }
  self.limit = next.clamp(min=r.min, max=r.max)
}

///|
/// A concurrency limit that adapts to the response times of the calls it lets
/// through.
pub struct Limiter {
  adapt : &Adapt
  mut flying : Int32
}

///|
/// A limiter on one of the rules that ship.
pub fn Limiter::new(
  rule~ : Rule = Vegas(vegas),
  roll~ : () -> Double = () => 0.5,
) -> Limiter {
  let adapt : &Adapt = match rule {
    Fixed(n) => (Still::{ limit: n, } : &Adapt)
    Aimd(r) => (AimdLimit::{ rule: r, limit: r.initial, } : &Adapt)
    Vegas(r) =>
      (
        VegasLimit::{
          rule: r,
          roll,
          estimate: r.initial.to_double(),
          noload: 0L,
          count: 0,
          jitter: 0.5 + 0.5 * roll(),
        } : &Adapt)
    Gradient(r) =>
      (
        GradientLimit::{
          rule: r,
          estimate: r.initial.to_double(),
          long: 0.0,
          sum: 0.0,
          count: 0,
        } : &Adapt)
    MinRtt(r) => {
      let limit = MinRttLimit::{
        rule: r,
        roll,
        estimate: r.initial.to_double(),
        fastest: 0.0,
        countdown: 0,
      }
      limit.countdown = if r.probe > 0 { limit.next_probe() } else { 0 }
      (limit : &Adapt)
    }
  }
  { adapt, flying: 0, }
}

///|
/// A limiter on a rule of your own.
pub fn Limiter::custom(adapt : &Adapt) -> Limiter {
  { adapt, flying: 0, }
}

///|
/// The most calls that may be in flight now.
pub fn Limiter::limit(self : Limiter) -> Int32 {
  self.adapt.limit()
}

///|
/// How many calls are in flight.
pub fn Limiter::flying(self : Limiter) -> Int32 {
  self.flying
}

///|
/// Ask to start one call at `now`, in nanoseconds from the caller's clock.
pub fn Limiter::acquire(self : Limiter, now : Int64) -> Lease? {
  if self.flying >= self.adapt.limit() {
    return None
  }
  self.flying += 1
  Some({ limiter: self, start: now, flying: self.flying, })
}

///|
/// A call the limiter let through. Exactly one of `pass`, `fail` and `ignore`
/// settles it.
pub struct Lease {
  limiter : Limiter
  start : Int64
  flying : Int32
}

///|
/// The call finished at `now`, and its response time is a sample.
pub fn Lease::pass(self : Lease, now : Int64) -> Unit {
  self.settle(now, false)
}

///|
/// The call timed out or was refused further down at `now`: the rule backs off.
pub fn Lease::fail(self : Lease, now : Int64) -> Unit {
  self.settle(now, true)
}

///|
/// The call ended in a way that says nothing about load, such as a bad request.
pub fn Lease::ignore(self : Lease) -> Unit {
  self.limiter.flying -= 1
}

///|
fn Lease::settle(self : Lease, now : Int64, dropped : Bool) -> Unit {
  let l = self.limiter
  l.flying -= 1
  l.adapt.sample({ rtt: now - self.start, flying: self.flying, dropped, })
}
