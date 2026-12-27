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
  Fixed(@moondate.Span, (Int32) -> Out)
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
struct Schedule[In, Out] {
  kind : SchedKind[In, Out]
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
/// Continues forever on a fixed wall-clock cadence anchored at `start(now~)`,
/// compensating for execution time so slow steps do not drift the schedule.
pub fn[In] Schedule::fixed(interval : @moondate.Span) -> Schedule[In, Int32] {
  { kind: Fixed(interval, n => n), }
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
/// Folds each emitted output into an accumulator state starting from `init`.
pub fn[In, Out, Acc] Schedule::fold(
  self : Schedule[In, Out],
  init : Acc,
  f : (Acc, Out) -> Acc,
) -> Schedule[In, Acc] {
  {
    kind: Mapped(fn(now) {
      let inner = self.start(now~)
      let mut acc = init
      {
        step: fn(x, t, r) {
          let d = inner.next(x, now=t, random=r)
          acc = f(acc, d.output)
          { cont: d.cont, delay: d.delay, output: acc, }
        },
      }
    }),
  }
}

///|
/// Dynamically adjusts each emitted delay using the current observation `input`
/// and computed `delay`.
pub fn[In, Out] Schedule::modify_delay(
  self : Schedule[In, Out],
  f : (In, @moondate.Span) -> @moondate.Span,
) -> Schedule[In, Out] {
  {
    kind: Mapped(fn(now) {
      let inner = self.start(now~)
      {
        step: fn(x, t, r) {
          let d = inner.next(x, now=t, random=r)
          let next_delay = if d.cont { f(x, d.delay) } else { d.delay }
          { cont: d.cont, delay: next_delay, output: d.output, }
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
