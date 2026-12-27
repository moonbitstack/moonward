// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// How many slots a [`MinRtt`] rule adds on top of each estimate.
#derive(Eq, Debug)
pub(all) enum Queue {
  /// The square root of the current limit, never less than this.
  Root(Int32)
  /// Always this many.
  Fixed(Int32)
}

///|
pub extend Queue with Debug::{to_repr}

///|
pub extend Queue with Eq::{not_equal, equal}

///|
/// The first gradient rule: the gradient between the fastest response time seen and
/// the latest one.
#derive(Eq, Debug)
pub(all) struct MinRtt {
  /// The limit before any call has finished.
  initial : Int32
  /// The limit never goes under this.
  min : Int32
  /// The limit never goes over this.
  max : Int32
  /// How far towards a lower estimate the limit moves, from 0 to 1.
  smoothing : Double
  /// Slots added to every estimate.
  queue : Queue
  /// How much slower than the fastest call a call may be before the limit shrinks.
  tolerance : Double
  /// Calls between probes; 0 never probes.
  probe : Int32
  /// The share of the limit kept after a drop.
  backoff : Double
}

///|
pub extend MinRtt with Debug::{to_repr}

///|
pub extend MinRtt with Eq::{not_equal, equal}

///|
/// The preset, the same numbers as Netflix concurrency-limits' first gradient rule.
pub let min_rtt : MinRtt = {
  initial: 50,
  min: 1,
  max: 1000,
  smoothing: 0.2,
  queue: Root(4),
  tolerance: 2.0,
  probe: 1000,
  backoff: 0.9,
}

///|
/// The first gradient rule by name, every knob with the preset's value.
pub fn MinRtt::new(
  initial~ : Int32 = min_rtt.initial,
  min~ : Int32 = min_rtt.min,
  max~ : Int32 = min_rtt.max,
  smoothing~ : Double = min_rtt.smoothing,
  queue~ : Queue = min_rtt.queue,
  tolerance~ : Double = min_rtt.tolerance,
  probe~ : Int32 = min_rtt.probe,
  backoff~ : Double = min_rtt.backoff,
) -> MinRtt {
  { initial, min, max, smoothing, queue, tolerance, probe, backoff, }
}

///|
/// Resolve a base `MinRtt` policy against flat overrides using `@moonknob`.
#callsite(autofill(loc))
pub fn MinRtt::resolve(
  base~ : MinRtt = min_rtt,
  initial? : Int32,
  min? : Int32,
  max? : Int32,
  smoothing? : Double,
  queue? : Queue,
  tolerance? : Double,
  probe? : Int32,
  backoff? : Double,
  wins~ : @moonknob.Wins = Extra,
  clash~ : @moonknob.OnClash[MinRtt] = Ignore,
  loc~ : SourceLoc,
) -> MinRtt {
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
  let next_smoothing = match smoothing {
    Some(v) if pick("smoothing", true) => v
    _ => base.smoothing
  }
  let next_queue = match queue {
    Some(v) if pick("queue", true) => v
    _ => base.queue
  }
  let next_tolerance = match tolerance {
    Some(v) if pick("tolerance", true) => v
    _ => base.tolerance
  }
  let next_probe = match probe {
    Some(v) if pick("probe", true) => v
    _ => base.probe
  }
  let next_backoff = match backoff {
    Some(v) if pick("backoff", true) => v
    _ => base.backoff
  }
  let merged : MinRtt = {
    initial: next_initial,
    min: next_min,
    max: next_max,
    smoothing: next_smoothing,
    queue: next_queue,
    tolerance: next_tolerance,
    probe: next_probe,
    backoff: next_backoff,
  }
  clash.settle(base, merged, names, "MinRtt::resolve: base and arguments", loc~)
}

///|
priv struct MinRttLimit {
  rule : MinRtt
  roll : () -> Double
  mut estimate : Double
  mut fastest : Double
  mut countdown : Int32
}

///|
fn jmin(a : Double, b : Double) -> Double {
  if a != a || b != b {
    0.0 / 0.0
  } else if a < b {
    a
  } else {
    b
  }
}

///|
fn jmax(a : Double, b : Double) -> Double {
  if a != a || b != b {
    0.0 / 0.0
  } else if a > b {
    a
  } else {
    b
  }
}

///|
fn MinRttLimit::queue(self : MinRttLimit) -> Double {
  let limit = self.estimate.to_int()
  match self.rule.queue {
    Fixed(n) => n.to_double()
    Root(least) => {
      let root = limit.to_double().sqrt().to_int()
      let root = if limit < 1000 && root < 1 { 1 } else { root }
      (if root > least { root } else { least }).to_double()
    }
  }
}

///|
fn MinRttLimit::next_probe(self : MinRttLimit) -> Int32 {
  let probe = self.rule.probe
  probe + ((self.roll)() * probe.to_double()).to_int()
}

///|
impl Adapt for MinRttLimit with fn limit(self) {
  self.estimate.to_int()
}

///|
impl Adapt for MinRttLimit with fn sample(self, s) {
  let r = self.rule
  let queue = self.queue()
  if r.probe > 0 {
    let due = self.countdown <= 0
    self.countdown -= 1
    if due {
      self.countdown = self.next_probe()
      self.estimate = jmax(r.min.to_double(), queue)
      self.fastest = 0.0
      return
    }
  }
  let rtt = s.rtt.to_double()
  if self.fastest == 0.0 || rtt < self.fastest {
    self.fastest = rtt
  }
  let gradient = jmax(0.5, jmin(1.0, r.tolerance * self.fastest / rtt))
  let est = self.estimate
  let mut next = if s.dropped {
    est * r.backoff
  } else if s.flying.to_double() < est / 2.0 {
    return
  } else {
    est * gradient + queue
  }
  if next < est {
    next = jmax(
      r.min.to_double(),
      est * (1.0 - r.smoothing) + r.smoothing * next,
    )
  }
  self.estimate = jmax(queue, jmin(r.max.to_double(), next))
}
