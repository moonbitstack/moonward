// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// How much randomness goes into a delay.
///
/// A retry with no jitter makes every client that failed together try again
/// together, which is how one outage becomes a second one. `Full`, `Equal` and
/// `Decorrelated` are the three shapes the literature names and measures;
/// `Spread` keeps the wait within a fraction of the ceiling instead, which is the
/// easier one to reason about when the schedule is fixed by something else:
///
/// | | |
/// |:--:|:--|
/// | `Rigid` | the computed delay, unchanged. Reproducible, and it synchronises clients |
/// | `Full` | uniform over `[0, cap]`. The one that spreads clients furthest |
/// | `Equal` | half the cap plus uniform over `[0, cap/2]`. Keeps a floor under the wait |
/// | `Decorrelated` | uniform over `[base, previous × 3]`. Grows from where it last landed rather than from the attempt number |
/// | `Spread(f)` | uniform over `[cap × (1 − f), cap × (1 + f)]`, `f` held to `[0, 1]`. So the wait can pass the cap by `f` |
#derive(Eq, Debug)
pub(all) enum Jitter {
  Rigid
  Full
  Equal
  Decorrelated
  Spread(Double)
}

///|
pub extend Jitter with Debug::{to_repr}

///|
pub extend Jitter with Eq::{not_equal, equal}

///|
/// When to try again, and how long to wait first.
///
/// The preset is [`backoff`]. Build another with [`Backoff::new`], or update one in
/// place with `{ ..backoff, attempts: 5 }`.
#derive(Eq, Debug)
pub(all) struct Backoff {
  base : @moondate.Span
  factor : Double
  cap : @moondate.Span
  attempts : Int32
  jitter : Jitter
}

///|
pub extend Backoff with Debug::{to_repr}

///|
pub extend Backoff with Eq::{not_equal, equal}

///|
/// The preset: three attempts, a hundred milliseconds doubling to a one-second
/// ceiling, spread by a fifth either way.
///
/// Each wait is the computed ceiling spread by a fifth below or above it, so a
/// plan of `0.8` to `1.2` of the schedule is easy to explain to whoever asks why
/// the second retry waited 168 ms and not 200.
pub let backoff : Backoff = {
  base: @moondate.Span::new(millis=100L),
  factor: 2.0,
  cap: @moondate.Span::new(seconds=1L),
  attempts: 3,
  jitter: Spread(0.2),
}

///|
/// A backoff by name, every knob with the preset's value.
///
/// # Parameters
/// - `base` : the wait before the first retry, `100 ms` in the preset
/// - `factor` : what each wait is multiplied by, `2.0` in the preset
/// - `cap` : the ceiling that multiplication is held to, `1 s` in the preset
/// - `attempts` : calls allowed in total, the first one included; `3` in the preset
/// - `jitter` : how much of that schedule is randomised, `Spread(0.2)` in the preset
pub fn Backoff::new(
  base~ : @moondate.Span = backoff.base,
  factor~ : Double = backoff.factor,
  cap~ : @moondate.Span = backoff.cap,
  attempts~ : Int32 = backoff.attempts,
  jitter~ : Jitter = backoff.jitter,
) -> Backoff {
  { base, factor, cap, attempts, jitter, }
}

///|
/// Resolve a base `Backoff` policy against flat overrides using `@moonknob` precedence.
#callsite(autofill(loc))
pub fn Backoff::resolve(
  config~ : Backoff = backoff,
  base? : @moondate.Span,
  factor? : Double,
  cap? : @moondate.Span,
  attempts? : Int32,
  jitter? : Jitter,
  wins~ : @moonknob.Wins = Extra,
  clash~ : @moonknob.OnClash[Backoff] = Ignore,
  loc~ : SourceLoc,
) -> Backoff {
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
  let next_base = match base {
    Some(v) if pick("base", true) => v
    _ => config.base
  }
  let next_factor = match factor {
    Some(v) if pick("factor", true) => v
    _ => config.factor
  }
  let next_cap = match cap {
    Some(v) if pick("cap", true) => v
    _ => config.cap
  }
  let next_attempts = match attempts {
    Some(v) if pick("attempts", true) => v
    _ => config.attempts
  }
  let next_jitter = match jitter {
    Some(v) if pick("jitter", true) => v
    _ => config.jitter
  }
  let merged : Backoff = {
    base: next_base,
    factor: next_factor,
    cap: next_cap,
    attempts: next_attempts,
    jitter: next_jitter,
  }
  clash.settle(
    config,
    merged,
    names,
    "Backoff::resolve: config and arguments",
    loc~,
  )
}

///|
/// Whether a call that has made `made` attempts may make another.
///
/// The first attempt is 1, so a policy of three attempts allows two retries.
///
/// # Parameters
/// - `made` : attempts made so far, the first attempt being one
pub fn Backoff::more(self : Backoff, made : Int32) -> Bool {
  made < self.attempts && made >= 0
}

///|
/// The undelayed ceiling before the `retry`-th retry, the first retry being 1:
/// `min(base × factor^(retry-1), cap)`.
///
/// This is what a jitter-free client sleeps and what every other strategy draws
/// within, so it is public: a caller comparing this library against a policy
/// written elsewhere compares this.
///
/// # Parameters
/// - `retry` : which retry, the first being one; zero or less returns nothing
pub fn Backoff::ceiling(self : Backoff, retry : Int32) -> @moondate.Span {
  if retry < 1 {
    return @moondate.Span::new()
  }
  let mut nanos = self.base.nanos.to_double()
  for i = 1; i < retry; i = i + 1 {
    nanos = nanos * self.factor
    if nanos >= self.cap.nanos.to_double() {
      return self.cap
    }
  }
  if nanos >= self.cap.nanos.to_double() {
    self.cap
  } else {
    { nanos: nanos.to_int64(), }
  }
}

///|
/// How long to wait before the `retry`-th retry.
///
/// `random` is a value in `[0, 1)` that the caller draws; passing the same one
/// twice gives the same delay twice, which is what makes a retry sequence testable.
/// `previous` is what the last delay turned out to be, which only `Decorrelated`
/// reads — it grows from where it landed rather than from the attempt number.
///
/// # Parameters
/// - `retry` : which retry this is, the first being one
/// - `random` : a draw from `[0, 1)` that the strategy scales; the same draw gives the same wait
/// - `previous` : what the last wait turned out to be; only `Decorrelated` reads it
pub fn Backoff::delay(
  self : Backoff,
  retry : Int32,
  random~ : Double = 0.0,
  previous~ : @moondate.Span = @moondate.Span::new(),
) -> @moondate.Span {
  let ceiling = self.ceiling(retry)
  match self.jitter {
    Rigid => ceiling
    Full => { nanos: (ceiling.nanos.to_double() * clamp(random)).to_int64(), }
    Spread(f) => {
      let f = if f < 0.0 { 0.0 } else if f > 1.0 { 1.0 } else { f }
      let scale = 1.0 - f + 2.0 * f * clamp(random)
      { nanos: (ceiling.nanos.to_double() * scale).to_int64(), }
    }
    Equal => {
      let half = ceiling.nanos / 2L
      { nanos: half + (half.to_double() * clamp(random)).to_int64(), }
    }
    Decorrelated => {
      let low = self.base.nanos
      let high = if previous.nanos <= 0L {
        self.base.nanos * 3L
      } else {
        previous.nanos * 3L
      }
      let top = if high > self.cap.nanos { self.cap.nanos } else { high }
      if top <= low {
        { nanos: low, }
      } else {
        { nanos: low + ((top - low).to_double() * clamp(random)).to_int64(), }
      }
    }
  }
}

///|
/// Every delay a run of retries would wait, for a caller that wants the whole
/// sequence rather than one step — a test, or a log line explaining a plan.
///
/// `randoms` supplies the draws; when it runs short the remaining steps use zero,
/// which is the low end of whatever strategy is in force.
///
/// # Parameters
/// - `randoms` : the draws to use, one per retry; when it runs short the rest use zero
pub fn Backoff::schedule(
  self : Backoff,
  randoms~ : ArrayView[Double] = [][:],
) -> Array[@moondate.Span] {
  let out : Array[@moondate.Span] = []
  let mut previous = @moondate.Span::new()
  for retry = 1; retry < self.attempts; retry = retry + 1 {
    let random = if retry - 1 < randoms.length() {
      randoms[retry - 1]
    } else {
      0.0
    }
    let d = self.delay(retry, random~, previous~)
    out.push(d)
    previous = d
  }
  out
}

///|
/// A draw held to `[0, 1)`, so a caller passing something outside it gets a delay
/// inside the policy rather than one outside it.
fn clamp(v : Double) -> Double {
  if v < 0.0 {
    0.0
  } else if v >= 1.0 {
    0.999999999
  } else {
    v
  }
}
