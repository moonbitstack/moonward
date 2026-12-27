// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// TCP Vegas carried over to requests: the shortest response time seen is the
/// time with no queue, and how far a call's time is over it says how many calls
/// are queued. A short queue grows the limit, a long one shrinks it.
///
/// The preset is [`vegas`]. Build another with [`Vegas::new`], or update one in
/// place with `{ ..vegas, smoothing: 0.5 }`.
#derive(Eq, Debug)
pub(all) struct Vegas {
  /// The limit before any call has finished.
  initial : Int32
  /// The limit never goes over this.
  max : Int32
  /// How far towards each new estimate the limit moves, from 0 to 1.
  smoothing : Double
  /// Under this many queued calls, times the logarithm, the limit grows by one step.
  alpha : Int32
  /// Over this many queued calls, times the logarithm, the limit shrinks by one step.
  beta : Int32
  /// At or under this many queued calls, times the logarithm, the limit grows by `beta` at once.
  threshold : Int32
  /// How much one step moves the limit, times the logarithm.
  step : Int32
  /// Calls per unit of limit between measurements of the no-queue time.
  probe : Int32
}

///|
pub extend Vegas with Debug::{to_repr}

///|
pub extend Vegas with Eq::{not_equal, equal}

///|
/// The preset, the same numbers as Netflix concurrency-limits.
pub let vegas : Vegas = {
  initial: 20,
  max: 1000,
  smoothing: 1.0,
  alpha: 3,
  beta: 6,
  threshold: 1,
  step: 1,
  probe: 30,
}

///|
/// A rule by name, every knob with the preset's value.
pub fn Vegas::new(
  initial~ : Int32 = vegas.initial,
  max~ : Int32 = vegas.max,
  smoothing~ : Double = vegas.smoothing,
  alpha~ : Int32 = vegas.alpha,
  beta~ : Int32 = vegas.beta,
  threshold~ : Int32 = vegas.threshold,
  step~ : Int32 = vegas.step,
  probe~ : Int32 = vegas.probe,
) -> Vegas {
  { initial, max, smoothing, alpha, beta, threshold, step, probe, }
}

///|
/// Resolve a base `Vegas` policy against flat overrides using `@moonknob`.
#callsite(autofill(loc))
pub fn Vegas::resolve(
  base~ : Vegas = vegas,
  initial? : Int32,
  max? : Int32,
  smoothing? : Double,
  alpha? : Int32,
  beta? : Int32,
  threshold? : Int32,
  step? : Int32,
  probe? : Int32,
  wins~ : @moonknob.Wins = Extra,
  clash~ : @moonknob.OnClash[Vegas] = Ignore,
  loc~ : SourceLoc,
) -> Vegas {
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
  let next_max = match max {
    Some(v) if pick("max", true) => v
    _ => base.max
  }
  let next_smoothing = match smoothing {
    Some(v) if pick("smoothing", true) => v
    _ => base.smoothing
  }
  let next_alpha = match alpha {
    Some(v) if pick("alpha", true) => v
    _ => base.alpha
  }
  let next_beta = match beta {
    Some(v) if pick("beta", true) => v
    _ => base.beta
  }
  let next_threshold = match threshold {
    Some(v) if pick("threshold", true) => v
    _ => base.threshold
  }
  let next_step = match step {
    Some(v) if pick("step", true) => v
    _ => base.step
  }
  let next_probe = match probe {
    Some(v) if pick("probe", true) => v
    _ => base.probe
  }
  let merged : Vegas = {
    initial: next_initial,
    max: next_max,
    smoothing: next_smoothing,
    alpha: next_alpha,
    beta: next_beta,
    threshold: next_threshold,
    step: next_step,
    probe: next_probe,
  }
  clash.settle(base, merged, names, "Vegas::resolve: base and arguments", loc~)
}

///|
/// The decimal logarithm of `n` rounded down, and at least one.
fn log10(n : Int32) -> Int32 {
  let mut k = 0
  let mut m = n
  while m >= 10 {
    m = m / 10
    k += 1
  }
  if k < 1 {
    1
  } else {
    k
  }
}

///|
priv struct VegasLimit {
  rule : Vegas
  roll : () -> Double
  mut estimate : Double
  mut noload : Int64
  mut count : Int32
  mut jitter : Double
}

///|
impl Adapt for VegasLimit with fn limit(self) {
  self.estimate.to_int()
}

///|
impl Adapt for VegasLimit with fn sample(self, s) {
  if s.rtt <= 0L {
    return
  }
  let r = self.rule
  self.count += 1
  if self.jitter * r.probe.to_double() * self.estimate <= self.count.to_double() {
    self.jitter = 0.5 + 0.5 * (self.roll)()
    self.count = 0
    self.noload = s.rtt
    return
  }
  if self.noload == 0L || s.rtt < self.noload {
    self.noload = s.rtt
    return
  }
  let est = self.estimate
  let log = log10(est.to_int())
  let queued = (est * (1.0 - self.noload.to_double() / s.rtt.to_double()))
    .ceil()
    .to_int()
  let next = if s.dropped {
    est - (r.step * log).to_double()
  } else if (s.flying * 2).to_double() < est {
    return
  } else if queued <= r.threshold * log {
    est + (r.beta * log).to_double()
  } else if queued < r.alpha * log {
    est + (r.step * log).to_double()
  } else if queued > r.beta * log {
    est - (r.step * log).to_double()
  } else {
    return
  }
  let next = next.clamp(min=1.0, max=r.max.to_double())
  self.estimate = (1.0 - r.smoothing) * est + r.smoothing * next
}
