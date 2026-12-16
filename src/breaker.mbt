// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// The constants of probability-based client-side throttling.
///
/// The preset is [`sre`]. Build another with [`Sre::new`], or update one in place
/// with `{ ..sre, k: 2.0 }`.
#derive(Eq, Debug)
pub(all) struct Sre {
  /// How many calls each success pays for. At 1.5 a backend is left alone until
  /// more than a third of its calls fail.
  k : Double
  /// What `k` decays to while every bucket at the head of the window is failing,
  /// so past successes count for less the longer an outage lasts.
  floor : Double
  /// Calls every backend gets regardless, which keeps a quiet one from throttling
  /// itself over two bad calls.
  protection : Double
  /// After this long with nothing let through, one call is let through anyway, so
  /// a backend that has recovered is noticed.
  probe : @moondate.Span
  /// Buckets in the window.
  size : Int32
  /// How far back the window reaches.
  window : @moondate.Span
}

///|
pub extend Sre with Debug::{to_repr}

///|
pub extend Sre with Eq::{not_equal, equal}

///|
/// The preset: `k` 1.5 decaying to 1.1, five calls of protection, a probe every
/// second, and ten seconds of history in forty buckets.
///
/// `k` and `protection` are the slope and the floor of the standard client-side
/// throttling formula; the decay, the probe and the recovery scaling are what
/// keep a long outage from hurting past successes, and a short one from being
/// remembered for long.
pub let sre : Sre = {
  k: 1.5,
  floor: 1.1,
  protection: 5.0,
  probe: @moondate.Span::new(seconds=1L),
  size: 40,
  window: @moondate.Span::new(seconds=10L),
}

///|
/// A policy by name, every knob with the preset's value.
///
/// # Parameters
/// - `k` : how many calls each success pays for; the preset's `1.5` leaves a backend alone until more than a third of its calls fail
/// - `floor` : what `k` decays to during an outage, `1.1` in the preset
/// - `protection` : calls every backend gets regardless, `5` in the preset
/// - `probe` : how long with nothing let through before one call is let through anyway
/// - `size` : buckets in the window, `40` in the preset
/// - `window` : how far back the window reaches, `10 s` in the preset
pub fn Sre::new(
  k~ : Double = sre.k,
  floor~ : Double = sre.floor,
  protection~ : Double = sre.protection,
  probe~ : @moondate.Span = sre.probe,
  size~ : Int32 = sre.size,
  window~ : @moondate.Span = sre.window,
) -> Sre {
  { k, floor, protection, probe, size, window, }
}

///|
/// Resolve a base `Sre` policy against flat overrides using `@moonknob` precedence.
#callsite(autofill(loc))
pub fn Sre::resolve(
  base~ : Sre = sre,
  k? : Double,
  floor? : Double,
  protection? : Double,
  probe? : @moondate.Span,
  size? : Int32,
  window? : @moondate.Span,
  wins~ : @moonknob.Wins = Extra,
  clash~ : @moonknob.OnClash[Sre] = Ignore,
  loc~ : SourceLoc,
) -> Sre {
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
  let next_k = match k {
    Some(v) if pick("k", true) => v
    _ => base.k
  }
  let next_floor = match floor {
    Some(v) if pick("floor", true) => v
    _ => base.floor
  }
  let next_protection = match protection {
    Some(v) if pick("protection", true) => v
    _ => base.protection
  }
  let next_probe = match probe {
    Some(v) if pick("probe", true) => v
    _ => base.probe
  }
  let next_size = match size {
    Some(v) if pick("size", true) => v
    _ => base.size
  }
  let next_window = match window {
    Some(v) if pick("window", true) => v
    _ => base.window
  }
  let merged : Sre = {
    k: next_k,
    floor: next_floor,
    protection: next_protection,
    probe: next_probe,
    size: next_size,
    window: next_window,
  }
  clash.settle(base, merged, names, "Sre::resolve: base and arguments", loc~)
}

///|
/// The window folded into runs. `failing` and `working` are runs
/// at the head of the window, not totals: a bucket that saw both a success and a
/// failure ends both runs, and an empty bucket ends neither.
priv struct Health {
  mut accepts : Int64
  mut total : Int64
  mut failing : Int64
  mut working : Int64
}

///|
/// A circuit breaker that sheds a fraction of calls rather than all of them.
///
/// There is no open, half-open and closed: the breaker keeps a rolling window of
/// outcomes and refuses each new call with a probability that grows with the
/// failures in it. A struggling backend keeps receiving as much as it can still
/// serve, instead of being cut off and then flooded again when it recovers.
///
/// With `accepts` successes out of `total` calls in the window, `failing` the run
/// of all-failure buckets at its head and `working` the run of all-success ones:
///
/// ```text
/// w     = max(k - (k - floor) × failing / size, floor)
/// drop  = (total - protection - w × accepts) / (total + 1)
/// drop ×= (size - working) / size
/// ```
///
/// A `drop` at or below zero lets everything through, which is the whole healthy
/// case.
pub struct Breaker {
  sre : Sre
  win : Window[Tally]
  mut last : Int64?
}

///|
/// A breaker with an empty window opening at `now`.
///
/// # Parameters
/// - `sre` : the policy; the [`sre`](#sre) preset by default
/// - `now` : the clock reading the window opens at, `0L` by default
pub fn Breaker::new(sre~ : Sre = sre, now~ : Int64 = 0L) -> Breaker {
  { sre, win: Window::new(size=sre.size, window=sre.window, now~), last: None, }
}

///|
fn Breaker::health(self : Breaker, now : Int64) -> Health {
  let h = Health::{ accepts: 0L, total: 0L, failing: 0L, working: 0L, }
  self.win.each(now, b => {
    h.accepts += b.success
    h.total += b.total
    if b.failure > 0L {
      h.working = 0L
    } else if b.success > 0L {
      h.working += 1L
    }
    if b.success > 0L {
      h.failing = 0L
    } else if b.failure > 0L {
      h.failing += 1L
    }
  })
  h
}

///|
/// The unscaled drop fraction, and the factor that eases it off as clean buckets
/// pile up.
fn Breaker::odds(self : Breaker, now : Int64) -> (Double, Double) {
  let h = self.health(now)
  let size = self.win.size().to_double()
  let { k, floor, protection, .. } = self.sre
  let w = k - (k - floor) * h.failing.to_double() / size
  let weighted = (if w > floor { w } else { floor }) * h.accepts.to_double()
  let drop = (h.total.to_double() - protection - weighted) /
    (h.total + 1L).to_double()
  (drop, (size - h.working.to_double()) / size)
}

///|
/// The fraction of calls the breaker would refuse at `now`, zero while the window
/// is healthy.
///
/// The probe is left out: this is the standing throttle, which is what a dashboard
/// or an alert wants.
///
/// # Parameters
/// - `now` : the caller's clock reading, in nanoseconds
pub fn Breaker::ratio(self : Breaker, now : Int64) -> Double {
  let (drop, ease) = self.odds(now)
  if drop <= 0.0 {
    0.0
  } else {
    drop * ease
  }
}

///|
/// Ask to make one call at `now`.
///
/// `roll` is a draw from `[0, 1)`; the call is refused when it falls under the
/// drop fraction. `Some` means go ahead, and the caller settles the promise once
/// the call has finished. A refusal is recorded as a `Drop`, so a breaker that is
/// refusing never reads back as idle and throttles itself off.
///
/// # Parameters
/// - `now` : the caller's clock reading, in nanoseconds
/// - `roll` : a draw from `[0, 1)`
pub fn Breaker::allow(self : Breaker, now : Int64, roll : Double) -> Promise? {
  let (drop, ease) = self.odds(now)
  if drop <= 0.0 {
    return Some({ breaker: self, })
  }
  if self.last is Some(t) && now - t > self.sre.probe.nanos {
    self.last = Some(now)
    return Some({ breaker: self, })
  }
  if roll < drop * ease {
    self.win.slot(now).add(Drop)
    None
  } else {
    self.last = Some(now)
    Some({ breaker: self, })
  }
}

///|
/// A call the breaker let through. Exactly one of `pass` and `fail` settles it;
/// until then the window holds no record of how the call went.
pub struct Promise {
  breaker : Breaker
}

///|
/// The call succeeded.
///
/// # Parameters
/// - `now` : the clock reading the call finished at
pub fn Promise::pass(self : Promise, now : Int64) -> Unit {
  self.breaker.win.slot(now).add(Success)
}

///|
/// The call failed.
///
/// # Parameters
/// - `now` : the clock reading the call finished at
pub fn Promise::fail(self : Promise, now : Int64) -> Unit {
  self.breaker.win.slot(now).add(Failure)
}

///|
/// A call the breaker would not let through.
pub(all) suberror Unavailable

///|
pub impl Show for Unavailable with fn output(_self, logger) {
  logger.write_string("the breaker refused the call")
}

///|
pub extend Unavailable with Show::{output, to_string}

///|
/// `f` through the breaker, which is go-zero's `Do` and its siblings in one call.
///
/// A refusal raises [`Unavailable`], or answers with `fallback` when one is given.
/// An error from `f` is raised as it came, and counts against the breaker unless
/// `acceptable` says it is the caller's business rather than the service's: a not
/// found, a validation error.
///
/// # Parameters
/// - `now` : the caller's clock, in nanoseconds; read before the call and again after it
/// - `roll` : a draw from `[0, 1)`
/// - `f` : the call
/// - `acceptable` : which errors count as a success; none unless given
/// - `fallback` : the answer when the breaker refuses; [`Unavailable`] is raised unless given
#callsite(autofill(loc))
pub fn[T] Breaker::call(
  self : Breaker,
  now : () -> Int64,
  roll : Double,
  f : () -> T raise,
  acceptable? : (Error) -> Bool,
  fallback? : (Error) -> T raise,
  loc~ : SourceLoc,
) -> T raise {
  ignore(loc)
  guard self.allow(now(), roll) is Some(promise) else {
    match fallback {
      Some(answer) => return answer(Unavailable)
      None => raise Unavailable
    }
  }
  let outcome : Result[T, Error] = Ok(f()) catch { e => Err(e) }
  match outcome {
    Ok(value) => {
      promise.pass(now())
      value
    }
    Err(e) => {
      match acceptable {
        Some(ok) if ok(e) => promise.pass(now())
        _ => promise.fail(now())
      }
      raise e
    }
  }
}
