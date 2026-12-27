// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Configuration for the CoDel (Controlled Delay) queue sojourn controller
/// (Nichols & Jacobson, CACM 2012).
#derive(Eq, Debug)
pub(all) struct CodelConfig {
  /// Target maximum standing queue sojourn delay.
  target : @moondate.Span
  /// Sliding interval over which minimum sojourn must exceed `target` to drop.
  interval : @moondate.Span
}

///|
pub extend CodelConfig with Debug::{to_repr}

///|
pub extend CodelConfig with Eq::{not_equal, equal}

///|
/// Default CoDel preset: `5 ms` target sojourn, `100 ms` observation interval.
pub let codel : CodelConfig = {
  target: @moondate.Span::new(millis=5L),
  interval: @moondate.Span::new(millis=100L),
}

///|
/// Resolve a `CodelConfig` policy against flat overrides using `@moonknob`.
#callsite(autofill(loc))
pub fn CodelConfig::resolve(
  base~ : CodelConfig = codel,
  target? : @moondate.Span,
  interval? : @moondate.Span,
  wins~ : @moonknob.Wins = Extra,
  clash~ : @moonknob.OnClash[CodelConfig] = Ignore,
  loc~ : SourceLoc,
) -> CodelConfig {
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
  let next_target = match target {
    Some(v) if pick("target", true) => v
    _ => base.target
  }
  let next_interval = match interval {
    Some(v) if pick("interval", true) => v
    _ => base.interval
  }
  let merged : CodelConfig = { target: next_target, interval: next_interval, }
  clash.settle(
    base,
    merged,
    names,
    "CodelConfig::resolve: base and arguments",
    loc~,
  )
}

///|
/// Controlled Delay (`CoDel`) active queue management state machine.
///
/// Tracks whether queue sojourn delay stays continuously above `target` for a
/// full `interval`, then drops packets/requests with an inverse-square-root
/// spacing law (`interval / sqrt(count)`).
pub struct Codel {
  config : CodelConfig
  mut dropping : Bool
  mut first_above_at : Int64?
  mut drop_next : Int64
  mut count : Int32
  mut last_count : Int32
}

///|
/// Create a `Codel` controller in the non-dropping state.
pub fn Codel::new(config~ : CodelConfig = codel) -> Codel {
  {
    config,
    dropping: false,
    first_above_at: None,
    drop_next: 0L,
    count: 0,
    last_count: 0,
  }
}

///|
/// Whether the controller is currently in the active dropping phase.
pub fn Codel::is_dropping(self : Codel) -> Bool {
  self.dropping
}

///|
/// Next scheduled drop spacing `interval / sqrt(count)`.
fn Codel::control_law(self : Codel, t : Int64) -> Int64 {
  let c = if self.count < 1 { 1.0 } else { self.count.to_double() }
  let step = (self.config.interval.nanos.to_double() / c.sqrt()).to_int64()
  t + (if step < 1L { 1L } else { step })
}

///|
/// Observe one dequeued item's `sojourn` delay at `now` (nanoseconds).
///
/// Returns `true` when the item should be dropped early due to standing queue
/// buildup, and `false` when it should proceed.
pub fn Codel::should_drop(
  self : Codel,
  sojourn : @moondate.Span,
  now : Int64,
) -> Bool {
  let ok_to_drop = if sojourn.nanos < self.config.target.nanos {
    self.first_above_at = None
    false
  } else {
    match self.first_above_at {
      None => {
        self.first_above_at = Some(now + self.config.interval.nanos)
        false
      }
      Some(deadline) => now >= deadline
    }
  }
  if self.dropping {
    if !ok_to_drop {
      self.dropping = false
      return false
    }
    if now >= self.drop_next {
      self.count = self.count + 1
      self.drop_next = self.control_law(self.drop_next)
      return true
    }
    return false
  }
  if ok_to_drop {
    self.dropping = true
    let delta = self.count - self.last_count
    self.count = if delta > 1 &&
      now - self.drop_next < self.config.interval.nanos * 16L {
      delta
    } else {
      1
    }
    self.last_count = self.count
    self.drop_next = self.control_law(now)
    return true
  }
  false
}
