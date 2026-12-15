// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// One step outcome produced by stepping a [`Schedule`].
///
/// `cont` tells the caller whether another attempt should proceed after waiting
/// `delay`. `output` carries the schedule-specific value for that step (such as
/// attempt count, remaining budget, or mapped summary).
#derive(Eq, Debug)
pub(all) struct ScheduleDecision[Out] {
  cont : Bool
  delay : @moondate.Span
  output : Out
}

///|
pub extend ScheduleDecision with Debug::{to_repr}

///|
pub extend ScheduleDecision with Eq::{not_equal, equal}

///|
priv enum SchedKind[In, Out] {
  Once(Out)
  Forever((Int32) -> Out)
  Recurs(Int32, (Int32) -> Out)
  Spaced(@moondate.Span, (Int32) -> Out)
  Exponential(@moondate.Span, Double, @moondate.Span, (@moondate.Span) -> Out)
  Fibonacci(@moondate.Span, @moondate.Span, (@moondate.Span) -> Out)
  FromBackoff(Backoff, (Int32) -> Out)
  FromDeadline(Deadline, (Int64) -> Out)
  MaxElapsed(Schedule[In, Out], @moondate.Span)
  WhileInput(Schedule[In, Out], (In) -> Bool)
  Jittered(Schedule[In, Out], Jitter)
  Mapped((Int64) -> StepperState[In, Out])
  And(Schedule[In, Out], Schedule[In, Out])
  Or(Schedule[In, Out], Schedule[In, Out])
  Then(Schedule[In, Out], Schedule[In, Out])
}

///|
/// A pure, composable, Sans-I/O retry, polling and backoff schedule forming a
/// distributive lattice under `&` (intersection: both continue, max delay) and
/// `|` (union: either continues, min delay), plus sequential composition `then`.
///
/// Nothing reads a clock or random generator; callers supply `now` (nanoseconds)
/// and `random` in `[0, 1)` to [`ScheduleRunner::next`].
pub struct Schedule[In, Out] {
  priv kind : SchedKind[In, Out]
}

///|
priv struct StepperState[In, Out] {
  step : (In, Int64, Double) -> ScheduleDecision[Out]
}

///|
/// Stateful execution cursor created by [`Schedule::start`].
pub struct ScheduleRunner[In, Out] {
  priv state : StepperState[In, Out]
}

///|
fn max_span(a : @moondate.Span, b : @moondate.Span) -> @moondate.Span {
  if a.nanos >= b.nanos {
    a
  } else {
    b
  }
}

///|
fn min_span(a : @moondate.Span, b : @moondate.Span) -> @moondate.Span {
  if a.nanos <= b.nanos {
    a
  } else {
    b
  }
}

///|
fn apply_jitter(
  delay : @moondate.Span,
  base : @moondate.Span,
  cap : @moondate.Span,
  jitter : Jitter,
  random : Double,
  previous : @moondate.Span,
) -> @moondate.Span {
  match jitter {
    Rigid => delay
    Full => { nanos: (delay.nanos.to_double() * clamp(random)).to_int64(), }
    Spread(f) => {
      let f = if f < 0.0 { 0.0 } else if f > 1.0 { 1.0 } else { f }
      let scale = 1.0 - f + 2.0 * f * clamp(random)
      { nanos: (delay.nanos.to_double() * scale).to_int64(), }
    }
    Equal => {
      let half = delay.nanos / 2L
      { nanos: half + (half.to_double() * clamp(random)).to_int64(), }
    }
    Decorrelated => {
      let low = base.nanos
      let high = if previous.nanos <= 0L {
        base.nanos * 3L
      } else {
        previous.nanos * 3L
      }
      let top = if cap.nanos > 0L && high > cap.nanos {
        cap.nanos
      } else {
        high
      }
      if top <= low {
        { nanos: low, }
      } else {
        { nanos: low + ((top - low).to_double() * clamp(random)).to_int64(), }
      }
    }
  }
}

///|
/// Stops immediately after zero delays (`cont: false`, `delay: 0`).
pub fn[In] Schedule::once() -> Schedule[In, Unit] {
  { kind: Once(()), }
}

///|
/// Continues forever with zero delay, outputting the 0-based attempt index.
pub fn[In] Schedule::forever() -> Schedule[In, Int32] {
  { kind: Forever(n => n), }
}

///|
/// Continues up to `limit` retries with zero delay, outputting the 0-based step.
pub fn[In] Schedule::recurs(limit : Int32) -> Schedule[In, Int32] {
  { kind: Recurs(limit, n => n), }
}

///|
/// Continues forever with a constant `interval` delay between steps.
pub fn[In] Schedule::spaced(interval : @moondate.Span) -> Schedule[In, Int32] {
  { kind: Spaced(interval, n => n), }
}

///|
/// Exponential delay starting at `base`, multiplied by `factor` each step and
/// clamped at `cap` (defaults to 60 seconds).
pub fn[In] Schedule::exponential(
  base : @moondate.Span,
  factor~ : Double = 2.0,
  cap~ : @moondate.Span = @moondate.Span::new(seconds=60L),
) -> Schedule[In, @moondate.Span] {
  { kind: Exponential(base, factor, cap, d => d), }
}

///|
/// Fibonacci-growing delay starting at `base`, clamped at `cap`.
pub fn[In] Schedule::fibonacci(
  base : @moondate.Span,
  cap~ : @moondate.Span = @moondate.Span::new(seconds=60L),
) -> Schedule[In, @moondate.Span] {
  { kind: Fibonacci(base, cap, d => d), }
}

///|
/// Adapts a [`Backoff`] policy into a [`Schedule`].
pub fn Backoff::to_schedule(self : Backoff) -> Schedule[Unit, Int32] {
  { kind: FromBackoff(self, n => n), }
}

///|
/// Adapts a [`Deadline`] budget into a [`Schedule`] that continues until the
/// deadline expires, outputting the remaining nanoseconds.
pub fn Deadline::to_schedule(self : Deadline) -> Schedule[Unit, Int64] {
  { kind: FromDeadline(self, rem => rem), }
}

///|
/// Stops once total elapsed time since `start(now~)` reaches `limit`.
pub fn[In, Out] Schedule::max_elapsed(
  self : Schedule[In, Out],
  limit : @moondate.Span,
) -> Schedule[In, Out] {
  { kind: MaxElapsed(self, limit), }
}

///|
/// Continues only while `pred(input)` holds.
pub fn[In, Out] Schedule::while_input(
  self : Schedule[In, Out],
  pred : (In) -> Bool,
) -> Schedule[In, Out] {
  { kind: WhileInput(self, pred), }
}

///|
/// Applies a [`Jitter`] strategy to delays emitted by `self`.
pub fn[In, Out] Schedule::jittered(
  self : Schedule[In, Out],
  jitter : Jitter,
) -> Schedule[In, Out] {
  { kind: Jittered(self, jitter), }
}

///|
/// Transforms the step output produced by `self`.
pub fn[In, A, B] Schedule::map(
  self : Schedule[In, A],
  f : (A) -> B,
) -> Schedule[In, B] {
  {
    kind: Mapped(fn(now) {
      let inner = self.start(now~)
      {
        step: fn(x, t, r) {
          let d = inner.next(x, now=t, random=r)
          { cont: d.cont, delay: d.delay, output: f(d.output), }
        },
      }
    }),
  }
}

///|
/// Intersection (`&`): continues only while BOTH schedules continue, waiting the
/// maximum of both delays.
pub impl[In, Out] BitAnd for Schedule[In, Out] with fn land(
  self : Schedule[In, Out],
  other : Schedule[In, Out],
) -> Schedule[In, Out] {
  { kind: And(self, other), }
}

///|
/// Union (`|`): continues while EITHER schedule continues, waiting the minimum
/// of both delays (or the continuing branch's delay when the other has stopped).
pub impl[In, Out] BitOr for Schedule[In, Out] with fn lor(
  self : Schedule[In, Out],
  other : Schedule[In, Out],
) -> Schedule[In, Out] {
  { kind: Or(self, other), }
}

///|
/// Sequential composition: runs `self` until it stops, then switches to `next`.
pub fn[In, Out] Schedule::then(
  self : Schedule[In, Out],
  next : Schedule[In, Out],
) -> Schedule[In, Out] {
  { kind: Then(self, next), }
}

///|
fn[In, Out] build_stepper(
  sched : Schedule[In, Out],
  start_now : Int64,
) -> StepperState[In, Out] {
  match sched.kind {
    Once(out) => {
      let zero = @moondate.Span::new()
      {
        step: fn(_in, _now, _rnd) { { cont: false, delay: zero, output: out, } },
      }
    }
    Forever(mk) => {
      let zero = @moondate.Span::new()
      let mut n = 0
      {
        step: fn(_in, _now, _rnd) {
          let cur = n
          n = n + 1
          { cont: true, delay: zero, output: mk(cur), }
        },
      }
    }
    Recurs(limit, mk) => {
      let zero = @moondate.Span::new()
      let mut n = 0
      {
        step: fn(_in, _now, _rnd) {
          let cur = n
          let ok = cur < limit
          if ok {
            n = n + 1
          }
          { cont: ok, delay: zero, output: mk(cur), }
        },
      }
    }
    Spaced(interval, mk) => {
      let mut n = 0
      {
        step: fn(_in, _now, _rnd) {
          let cur = n
          n = n + 1
          { cont: true, delay: interval, output: mk(cur), }
        },
      }
    }
    Exponential(base, factor, cap, mk) => {
      let mut cur = base.nanos.to_double()
      let cap_f = cap.nanos.to_double()
      {
        step: fn(_in, _now, _rnd) {
          let clamped = if cap.nanos > 0L && cur > cap_f { cap_f } else { cur }
          let span : @moondate.Span = { nanos: clamped.to_int64(), }
          cur = clamped * factor
          { cont: true, delay: span, output: mk(span), }
        },
      }
    }
    Fibonacci(base, cap, mk) => {
      let mut a = base.nanos
      let mut b = base.nanos
      let mut first = true
      {
        step: fn(_in, _now, _rnd) {
          let d = if first {
            first = false
            a
          } else {
            let next = a + b
            a = b
            b = if cap.nanos > 0L && next > cap.nanos {
              cap.nanos
            } else {
              next
            }
            a
          }
          let d_clamped = if cap.nanos > 0L && d > cap.nanos {
            cap.nanos
          } else {
            d
          }
          let span : @moondate.Span = { nanos: d_clamped, }
          { cont: true, delay: span, output: mk(span), }
        },
      }
    }
    FromBackoff(bo, mk) => {
      let mut made = 0
      let mut previous = @moondate.Span::new()
      {
        step: fn(_in, _now, rnd) {
          if !bo.more(made + 1) && made >= bo.attempts {
            return {
              cont: false,
              delay: @moondate.Span::new(),
              output: mk(made),
            }
          }
          if !bo.more(made) {
            return {
              cont: false,
              delay: @moondate.Span::new(),
              output: mk(made),
            }
          }
          // Retry 1 happens after attempt 1 (made=0 -> retry=1)
          let retry_idx = made + 1
          if retry_idx >= bo.attempts {
            made = made + 1
            return {
              cont: false,
              delay: @moondate.Span::new(),
              output: mk(made),
            }
          }
          let d = bo.delay(retry_idx, random=rnd, previous~)
          previous = d
          made = made + 1
          { cont: true, delay: d, output: mk(made), }
        },
      }
    }
    FromDeadline(dl, mk) => {
      let zero = @moondate.Span::new()
      {
        step: fn(_in, now, _rnd) {
          match dl.remaining(now) {
            None => { cont: true, delay: zero, output: mk(-1L), }
            Some(rem) =>
              { cont: !dl.expired(now), delay: zero, output: mk(rem.nanos), }
          }
        },
      }
    }
    MaxElapsed(inner, limit) => {
      let runner = build_stepper(inner, start_now)
      {
        step: fn(x, now, rnd) {
          let d = (runner.step)(x, now, rnd)
          let elapsed = now - start_now
          if limit.nanos > 0L && elapsed >= limit.nanos {
            { cont: false, delay: d.delay, output: d.output, }
          } else {
            d
          }
        },
      }
    }
    WhileInput(inner, pred) => {
      let runner = build_stepper(inner, start_now)
      {
        step: fn(x, now, rnd) {
          let d = (runner.step)(x, now, rnd)
          if pred(x) {
            d
          } else {
            { cont: false, delay: d.delay, output: d.output, }
          }
        },
      }
    }
    Jittered(inner, jitter) => {
      let runner = build_stepper(inner, start_now)
      let mut prev = @moondate.Span::new()
      let mut base = @moondate.Span::new()
      let mut has_base = false
      {
        step: fn(x, now, rnd) {
          let d = (runner.step)(x, now, rnd)
          if !d.cont {
            return d
          }
          if !has_base {
            base = d.delay
            has_base = true
          }
          let j = apply_jitter(
            d.delay,
            base,
            @moondate.Span::new(),
            jitter,
            rnd,
            prev,
          )
          prev = j
          { cont: true, delay: j, output: d.output, }
        },
      }
    }
    Mapped(factory) => factory(start_now)
    And(lhs, rhs) => {
      let ls = build_stepper(lhs, start_now)
      let rs = build_stepper(rhs, start_now)
      {
        step: fn(x, now, rnd) {
          let a = (ls.step)(x, now, rnd)
          let b = (rs.step)(x, now, rnd)
          {
            cont: a.cont && b.cont,
            delay: max_span(a.delay, b.delay),
            output: if a.cont {
              a.output
            } else {
              b.output
            },
          }
        },
      }
    }
    Or(lhs, rhs) => {
      let ls = build_stepper(lhs, start_now)
      let rs = build_stepper(rhs, start_now)
      {
        step: fn(x, now, rnd) {
          let a = (ls.step)(x, now, rnd)
          let b = (rs.step)(x, now, rnd)
          if a.cont && b.cont {
            { cont: true, delay: min_span(a.delay, b.delay), output: a.output, }
          } else if a.cont {
            a
          } else if b.cont {
            b
          } else {
            {
              cont: false,
              delay: min_span(a.delay, b.delay),
              output: a.output,
            }
          }
        },
      }
    }
    Then(first, second) => {
      let fs = build_stepper(first, start_now)
      let mut ss : StepperState[In, Out]? = None
      {
        step: fn(x, now, rnd) {
          match ss {
            Some(s) => (s.step)(x, now, rnd)
            None => {
              let d = (fs.step)(x, now, rnd)
              if d.cont {
                d
              } else {
                let s = build_stepper(second, now)
                ss = Some(s)
                (s.step)(x, now, rnd)
              }
            }
          }
        },
      }
    }
  }
}

///|
/// Starts a stateful [`ScheduleRunner`] anchored at `now` (nanoseconds).
pub fn[In, Out] Schedule::start(
  self : Schedule[In, Out],
  now~ : Int64 = 0L,
) -> ScheduleRunner[In, Out] {
  { state: build_stepper(self, now), }
}

///|
/// Advances the schedule by one observation `input` at `now` (nanoseconds).
pub fn[In, Out] ScheduleRunner::next(
  self : ScheduleRunner[In, Out],
  input : In,
  now~ : Int64 = 0L,
  random~ : Double = 0.0,
) -> ScheduleDecision[Out] {
  (self.state.step)(input, now, random)
}

///|
/// Evaluates a schedule over `inputs` and collects every delay while `cont` is true.
pub fn[In, Out] Schedule::delays(
  self : Schedule[In, Out],
  inputs : ArrayView[In],
  randoms~ : ArrayView[Double] = [][:],
  step_ns~ : Int64 = 0L,
) -> Array[@moondate.Span] {
  let runner = self.start(now=0L)
  let out : Array[@moondate.Span] = []
  let mut now = 0L
  for i = 0; i < inputs.length(); i = i + 1 {
    let rnd = if i < randoms.length() { randoms[i] } else { 0.0 }
    let d = runner.next(inputs[i], now~, random=rnd)
    if !d.cont {
      break
    }
    out.push(d.delay)
    now = now + (if step_ns > 0L { step_ns } else { d.delay.nanos })
  }
  out
}
