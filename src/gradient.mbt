// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// The gradient between a long-run average response time and the latest one: when
/// calls get slower than usual, the limit shrinks in proportion, and a few slots
/// are always added on top so it can find room to grow.
///
/// The preset is [`gradient`]. Build another with [`Gradient::new`], or update one
/// in place with `{ ..gradient, queue: 8 }`.
#derive(Eq, Debug)
pub(all) struct Gradient {
  /// The limit before any call has finished.
  initial : Int32
  /// The limit never goes under this.
  min : Int32
  /// The limit never goes over this.
  max : Int32
  /// How far towards each new estimate the limit moves, from 0 to 1.
  smoothing : Double
  /// Slots added to every estimate, room for the limit to grow into.
  queue : Int32
  /// Calls the long-run average spans; the first ten are a plain mean.
  window : Int32
  /// How much slower than the long-run average a call may be before the limit shrinks.
  tolerance : Double
}

///|
pub extend Gradient with Debug::{to_repr}

///|
pub extend Gradient with Eq::{not_equal, equal}

///|
/// The preset, the same numbers as Netflix concurrency-limits' second gradient rule.
pub let gradient : Gradient = {
  initial: 20,
  min: 20,
  max: 200,
  smoothing: 0.2,
  queue: 4,
  window: 600,
  tolerance: 1.5,
}

///|
/// A rule by name, every knob with the preset's value.
pub fn Gradient::new(
  initial~ : Int32 = gradient.initial,
  min~ : Int32 = gradient.min,
  max~ : Int32 = gradient.max,
  smoothing~ : Double = gradient.smoothing,
  queue~ : Int32 = gradient.queue,
  window~ : Int32 = gradient.window,
  tolerance~ : Double = gradient.tolerance,
) -> Gradient {
  { initial, min, max, smoothing, queue, window, tolerance, }
}

///|
/// Resolve a base `Gradient` policy against flat overrides using `@moonknob`.
#callsite(autofill(loc))
pub fn Gradient::resolve(
  base~ : Gradient = gradient,
  initial? : Int32,
  min? : Int32,
  max? : Int32,
  smoothing? : Double,
  queue? : Int32,
  window? : Int32,
  tolerance? : Double,
  wins~ : @moonknob.Wins = Extra,
  clash~ : @moonknob.OnClash[Gradient] = Ignore,
  loc~ : SourceLoc,
) -> Gradient {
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
  let next_window = match window {
    Some(v) if pick("window", true) => v
    _ => base.window
  }
  let next_tolerance = match tolerance {
    Some(v) if pick("tolerance", true) => v
    _ => base.tolerance
  }
  let merged : Gradient = {
    initial: next_initial,
    min: next_min,
    max: next_max,
    smoothing: next_smoothing,
    queue: next_queue,
    window: next_window,
    tolerance: next_tolerance,
  }
  clash.settle(
    base,
    merged,
    names,
    "Gradient::resolve: base and arguments",
    loc~,
  )
}

///|
priv struct GradientLimit {
  rule : Gradient
  mut estimate : Double
  mut long : Double
  mut sum : Double
  mut count : Int32
}

///|
impl Adapt for GradientLimit with fn limit(self) {
  self.estimate.to_int()
}

///|
/// Fold a response time into the long-run average: a plain mean over the first
/// ten, then an exponential average over `window`.
fn GradientLimit::average(self : GradientLimit, rtt : Double) -> Double {
  if self.count < 10 {
    self.count += 1
    self.sum += rtt
    self.long = self.sum / self.count.to_double()
  } else {
    let factor = 2.0 / (self.rule.window.to_double() + 1.0)
    self.long = self.long * (1.0 - factor) + rtt * factor
  }
  self.long
}

///|
impl Adapt for GradientLimit with fn sample(self, s) {
  let r = self.rule
  let short = s.rtt.to_double()
  let long = self.average(short)
  if long / short > 2.0 {
    self.long = self.long * 0.95
  }
  let est = self.estimate
  if s.flying.to_double() < est / 2.0 {
    return
  }
  let slope = (r.tolerance * long / short).clamp(min=0.5, max=1.0)
  let next = est * slope + r.queue.to_double()
  let next = est * (1.0 - r.smoothing) + next * r.smoothing
  self.estimate = next.clamp(min=r.min.to_double(), max=r.max.to_double())
}
