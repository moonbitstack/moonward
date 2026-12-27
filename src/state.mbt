// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Explicit state of a classic three-state circuit breaker.
#derive(Eq, Debug)
pub(all) enum BreakerState {
  /// Normal operation; calls flow through and outcomes fill the window.
  Closed
  /// Failing fast; calls are refused until `open_wait` elapses.
  Open
  /// Probing recovery; only `half_open_permits` calls are allowed through.
  HalfOpen
}

///|
pub extend BreakerState with Debug::{to_repr}

///|
pub extend BreakerState with Eq::{not_equal, equal}

///|
pub impl Show for BreakerState with fn output(self, logger) {
  match self {
    Closed => logger.write_string("Closed")
    Open => logger.write_string("Open")
    HalfOpen => logger.write_string("HalfOpen")
  }
}

///|
pub extend BreakerState with Show::{output, to_string}

///|
/// Configuration for [`StateBreaker`] (resilience4j / gobreaker / Polly style).
#derive(Eq, Debug)
pub(all) struct StateBreakerConfig {
  /// Failure fraction in `(0, 1]` that trips `Closed -> Open`.
  failure_rate : Double
  /// Slow-call fraction in `(0, 1]` that trips `Closed -> Open`.
  slow_call_rate : Double
  /// Calls taking at least this long count as slow (`0` disables slow-call detection).
  slow_call_duration : @moondate.Span
  /// Minimum recorded calls in the window before tripping is evaluated.
  min_calls : Int32
  /// Number of calls tracked when using the count-based sliding window.
  window_size : Int32
  /// Duration of the time-based sliding window when `use_time_window` is true.
  window_span : @moondate.Span
  /// When true, evaluate failure/slow rates over a time-based rolling window.
  use_time_window : Bool
  /// Cooldown duration spent in `Open` before transitioning to `HalfOpen`.
  open_wait : @moondate.Span
  /// Exact number of probe calls allowed in `HalfOpen`.
  half_open_permits : Int32
}

///|
pub extend StateBreakerConfig with Debug::{to_repr}

///|
pub extend StateBreakerConfig with Eq::{not_equal, equal}

///|
/// Default preset for [`StateBreakerConfig`].
pub let state_breaker : StateBreakerConfig = {
  failure_rate: 0.5,
  slow_call_rate: 1.0,
  slow_call_duration: @moondate.Span::new(seconds=5L),
  min_calls: 10,
  window_size: 20,
  window_span: @moondate.Span::new(seconds=10L),
  use_time_window: false,
  open_wait: @moondate.Span::new(seconds=30L),
  half_open_permits: 3,
}

///|
/// Resolve a `StateBreakerConfig` against flat overrides using `@moonknob`.
#callsite(autofill(loc))
pub fn StateBreakerConfig::resolve(
  base~ : StateBreakerConfig = state_breaker,
  failure_rate? : Double,
  slow_call_rate? : Double,
  slow_call_duration? : @moondate.Span,
  min_calls? : Int32,
  window_size? : Int32,
  window_span? : @moondate.Span,
  use_time_window? : Bool,
  open_wait? : @moondate.Span,
  half_open_permits? : Int32,
  wins~ : @moonknob.Wins = Extra,
  clash~ : @moonknob.OnClash[StateBreakerConfig] = Ignore,
  loc~ : SourceLoc,
) -> StateBreakerConfig {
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
  let next_failure_rate = match failure_rate {
    Some(v) if pick("failure_rate", true) => v
    _ => base.failure_rate
  }
  let next_slow_call_rate = match slow_call_rate {
    Some(v) if pick("slow_call_rate", true) => v
    _ => base.slow_call_rate
  }
  let next_slow_call_duration = match slow_call_duration {
    Some(v) if pick("slow_call_duration", true) => v
    _ => base.slow_call_duration
  }
  let next_min_calls = match min_calls {
    Some(v) if pick("min_calls", true) => v
    _ => base.min_calls
  }
  let next_window_size = match window_size {
    Some(v) if pick("window_size", true) => v
    _ => base.window_size
  }
  let next_window_span = match window_span {
    Some(v) if pick("window_span", true) => v
    _ => base.window_span
  }
  let next_use_time_window = match use_time_window {
    Some(v) if pick("use_time_window", true) => v
    _ => base.use_time_window
  }
  let next_open_wait = match open_wait {
    Some(v) if pick("open_wait", true) => v
    _ => base.open_wait
  }
  let next_half_open_permits = match half_open_permits {
    Some(v) if pick("half_open_permits", true) => v
    _ => base.half_open_permits
  }
  let merged : StateBreakerConfig = {
    failure_rate: next_failure_rate,
    slow_call_rate: next_slow_call_rate,
    slow_call_duration: next_slow_call_duration,
    min_calls: next_min_calls,
    window_size: next_window_size,
    window_span: next_window_span,
    use_time_window: next_use_time_window,
    open_wait: next_open_wait,
    half_open_permits: next_half_open_permits,
  }
  clash.settle(
    base,
    merged,
    names,
    "StateBreakerConfig::resolve: base and arguments",
    loc~,
  )
}

///|
/// Classic three-state circuit breaker (`Closed -> Open -> HalfOpen`) with
/// count-based or time-based sliding window, failure-rate and slow-call-rate
/// triggers, bounded half-open probes, and transition callbacks.
pub struct StateBreaker {
  config : StateBreakerConfig
  on_transition : ((BreakerState, BreakerState) -> Unit)?
  mut state : BreakerState
  mut opened_at : Int64
  mut half_open_issued : Int32
  mut half_open_passed : Int32
  records : Array[(Int64, Bool, Bool)]
}

///|
/// Construct a [`StateBreaker`] starting in `Closed`.
pub fn StateBreaker::new(
  config~ : StateBreakerConfig = state_breaker,
  on_transition? : (BreakerState, BreakerState) -> Unit,
) -> StateBreaker {
  {
    config,
    on_transition,
    state: Closed,
    opened_at: 0L,
    half_open_issued: 0,
    half_open_passed: 0,
    records: [],
  }
}

///|
fn StateBreaker::transition(
  self : StateBreaker,
  next : BreakerState,
  now : Int64,
) -> Unit {
  if self.state == next {
    return
  }
  let prev = self.state
  self.state = next
  match next {
    Closed => {
      self.records.clear()
      self.half_open_issued = 0
      self.half_open_passed = 0
    }
    Open => {
      self.opened_at = now
      self.half_open_issued = 0
      self.half_open_passed = 0
    }
    HalfOpen => {
      self.half_open_issued = 0
      self.half_open_passed = 0
    }
  }
  match self.on_transition {
    Some(cb) => cb(prev, next)
    None => ()
  }
}

///|
/// Current state, advancing `Open -> HalfOpen` if the cooldown has elapsed at `now`.
pub fn StateBreaker::state(self : StateBreaker, now : Int64) -> BreakerState {
  if self.state is Open && now - self.opened_at >= self.config.open_wait.nanos {
    self.transition(HalfOpen, now)
  }
  self.state
}

///|
fn StateBreaker::prune(self : StateBreaker, now : Int64) -> Unit {
  if self.config.use_time_window {
    let cut = now - self.config.window_span.nanos
    self.records.retain(r => r.0 > cut)
  } else {
    let cap = if self.config.window_size < 1 {
      1
    } else {
      self.config.window_size
    }
    while self.records.length() > cap {
      ignore(self.records.remove(0))
    }
  }
}

///|
/// Ask permission to execute one call at `now`. Returns `true` if admitted.
pub fn StateBreaker::allow(self : StateBreaker, now : Int64) -> Bool {
  match self.state(now) {
    Closed => true
    Open => false
    HalfOpen => {
      let limit = if self.config.half_open_permits < 1 {
        1
      } else {
        self.config.half_open_permits
      }
      if self.half_open_issued < limit {
        self.half_open_issued = self.half_open_issued + 1
        true
      } else {
        false
      }
    }
  }
}

///|
/// Record a completed call outcome at `now` with its measured `duration`.
pub fn StateBreaker::record(
  self : StateBreaker,
  now : Int64,
  duration : @moondate.Span,
  failed : Bool,
) -> Unit {
  let slow = self.config.slow_call_duration.nanos > 0L &&
    duration.nanos >= self.config.slow_call_duration.nanos
  match self.state(now) {
    Open => ()
    HalfOpen =>
      if failed {
        self.transition(Open, now)
      } else {
        self.half_open_passed = self.half_open_passed + 1
        let need = if self.config.half_open_permits < 1 {
          1
        } else {
          self.config.half_open_permits
        }
        if self.half_open_passed >= need {
          self.transition(Closed, now)
        }
      }
    Closed => {
      self.records.push((now, failed, slow))
      self.prune(now)
      let total = self.records.length()
      let min_calls = if self.config.min_calls < 1 {
        1
      } else {
        self.config.min_calls
      }
      if total >= min_calls {
        let mut fail_count = 0
        let mut slow_count = 0
        for r in self.records {
          if r.1 {
            fail_count = fail_count + 1
          }
          if r.2 {
            slow_count = slow_count + 1
          }
        }
        let fail_rate = fail_count.to_double() / total.to_double()
        let slow_rate = slow_count.to_double() / total.to_double()
        if fail_rate >= self.config.failure_rate ||
          slow_rate >= self.config.slow_call_rate {
          self.transition(Open, now)
        }
      }
    }
  }
}

///|
/// Record a completed call outcome using [`ErrorClass`] (`Broken` trips;
/// `Refused` and `Exceeded` do not count as service failures).
pub fn StateBreaker::record_class(
  self : StateBreaker,
  now : Int64,
  duration : @moondate.Span,
  cls : ErrorClass,
) -> Unit {
  self.record(now, duration, cls.trips_breaker())
}
