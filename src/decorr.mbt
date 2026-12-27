// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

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
