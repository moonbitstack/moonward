// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
priv struct StepperState[In, Out] {
  step : (In, Int64, Double) -> ScheduleDecision[Out]
}

///|
/// Stateful execution cursor created by [`Schedule::start`].
struct ScheduleRunner[In, Out] {
  state : StepperState[In, Out]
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
    Fixed(interval, mk) => {
      let step_ns = if interval.nanos < 1L { 1L } else { interval.nanos }
      let mut n = 0
      {
        step: fn(_in, now, _rnd) {
          let cur = n
          n = n + 1
          let elapsed = now - start_now
          let rem = if elapsed <= 0L {
            step_ns
          } else {
            let mod_val = elapsed % step_ns
            if mod_val == 0L {
              step_ns
            } else {
              step_ns - mod_val
            }
          }
          { cont: true, delay: { nanos: rem, }, output: mk(cur), }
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
