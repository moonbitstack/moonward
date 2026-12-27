// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Quota snapshot aligned with the IETF HTTP `RateLimit` header fields draft.
#derive(Eq, Debug)
pub(all) struct QuotaSnapshot {
  /// Maximum requests allowed in the burst or window.
  limit : Int32
  /// Remaining requests immediately available.
  remaining : Int32
  /// Duration until full quota is restored.
  reset_after : @moondate.Span
  /// Duration until the next request is admitted (`0` when `remaining > 0`).
  retry_after : @moondate.Span
}

///|
pub extend QuotaSnapshot with Debug::{to_repr}

///|
pub extend QuotaSnapshot with Eq::{not_equal, equal}

///|
/// A sliding window counter: at most `quota` events in any `window` long stretch.
///
/// The stamps of the events in the window are kept, so the count is exact rather
/// than the approximation a two-bucket scheme gives.
pub struct Sliding {
  quota : Int32
  window : @moondate.Span
  stamps : Array[Int64]
}

///|
/// An empty window.
///
/// # Parameters
/// - `quota` : events allowed in any `window`-long stretch
/// - `window` : the length of that stretch
pub fn Sliding::new(quota : Int32, window : @moondate.Span) -> Sliding {
  { quota, window, stamps: [], }
}

///|
/// Whether an event is within the quota now, counting it if it is.
///
/// # Parameters
/// - `now` : the caller's clock reading, in nanoseconds
pub fn Sliding::take(self : Sliding, now : Int64) -> Bool {
  self.forget(now)
  if self.stamps.length() < self.quota {
    self.stamps.push(now)
    return true
  }
  false
}

///|
/// How many events remain in the current window.
///
/// # Parameters
/// - `now` : the caller's clock reading, in nanoseconds
pub fn Sliding::left(self : Sliding, now : Int64) -> Int32 {
  self.forget(now)
  let used = self.stamps.length()
  if used >= self.quota {
    0
  } else {
    self.quota - used
  }
}

///|
/// When the window will next have room, which is when its oldest event falls out.
///
/// # Parameters
/// - `now` : the caller's clock reading, in nanoseconds
pub fn Sliding::next(self : Sliding, now : Int64) -> @moondate.Span {
  self.forget(now)
  if self.quota < 1 {
    return @moondate.Span::new(days=365L)
  }
  if self.stamps.length() < self.quota {
    return @moondate.Span::new()
  }
  let free = self.stamps[0] + self.window.nanos
  if free <= now {
    @moondate.Span::new()
  } else {
    { nanos: free - now, }
  }
}

///|
/// Drop the events that have fallen out of the window.
fn Sliding::forget(self : Sliding, now : Int64) -> Unit {
  let cut = now - self.window.nanos
  self.stamps.retain(stamp => stamp > cut)
}

///|
/// Return an IETF `RateLimit`-aligned snapshot of the sliding window at `now`.
pub fn Sliding::snapshot(self : Sliding, now : Int64) -> QuotaSnapshot {
  let remaining = self.left(now)
  let retry_after = self.next(now)
  let reset_after = if self.stamps.length() == 0 {
    @moondate.Span::new()
  } else {
    let newest_end = self.stamps[self.stamps.length() - 1] + self.window.nanos
    if newest_end > now {
      { nanos: newest_end - now, }
    } else {
      @moondate.Span::new()
    }
  }
  { limit: self.quota, remaining, reset_after, retry_after, }
}

///|
/// Where a [`Period`] stands after an event: under the quota, exactly on it, or
/// past it.
#derive(Eq, Debug)
pub(all) enum Quota {
  Under
  Hit
  Over
}

///|
pub extend Quota with Debug::{to_repr}

///|
pub extend Quota with Eq::{not_equal, equal}

///|
/// Where a [`Period`] stands: when the open period started, if one is open, and how
/// many events it has counted.
#derive(Eq, Debug)
pub(all) struct Usage {
  /// When the open period started on the caller's clock, `None` before the first
  /// event and after a period has closed.
  start : Int64?
  /// Events counted in the open period.
  used : Int32
}

///|
pub extend Usage with Debug::{to_repr}

///|
pub extend Usage with Eq::{not_equal, equal}

///|
/// What one event gets from a [`Period`]: where the quota stands after it, and the
/// state to keep.
#derive(Eq, Debug)
pub(all) struct Counted {
  /// Under, on or past the quota once this event is counted.
  quota : Quota
  /// The state to keep, whatever the quota says.
  state : Usage
}

///|
pub extend Counted with Debug::{to_repr}

///|
pub extend Counted with Eq::{not_equal, equal}

///|
/// A fixed window counter: at most `quota` events per `period`, the count starting
/// again when a period ends.
pub struct Period {
  quota : Int32
  period : Int64
  align : Bool
  mut state : Usage
}

///|
/// A counter no event has touched. A period shorter than a nanosecond is raised to
/// one.
///
/// # Parameters
/// - `quota` : events allowed per period
/// - `period` : how long a period is; anything under a nanosecond is raised to one
/// - `align` : open periods on multiples of `period` on the caller's clock instead of a period after first use
pub fn Period::new(
  quota : Int32,
  period : @moondate.Span,
  align~ : Bool = false,
) -> Period {
  {
    quota,
    period: if period.nanos < 1L {
      1L
    } else {
      period.nanos
    },
    align,
    state: { start: None, used: 0, },
  }
}

///|
/// The state of a period no event has touched.
pub fn Period::opening(self : Period) -> Usage {
  ignore(self)
  { start: None, used: 0, }
}

///|
/// `state` with the period closed if `now` is past it.
fn Period::rolled(self : Period, state : Usage, now : Int64) -> Usage {
  match state.start {
    Some(start) if now - start >= self.period => { start: None, used: 0, }
    _ => state
  }
}

///|
/// Count one event at `now` against `state`, leaving the period untouched.
pub fn Period::step(self : Period, state : Usage, now : Int64) -> Counted {
  let state = self.rolled(state, now)
  let start = match state.start {
    Some(start) => start
    None if self.align => now - (now % self.period + self.period) % self.period
    None => now
  }
  let used = state.used + 1
  let quota = if used < self.quota {
    Under
  } else if used == self.quota {
    Hit
  } else {
    Over
  }
  { quota, state: { start: Some(start), used, }, }
}

///|
/// Count one event at `now` and say where the quota stands.
pub fn Period::take(self : Period, now : Int64) -> Quota {
  let counted = self.step(self.state, now)
  self.state = counted.state
  counted.quota
}

///|
/// How many events remain in the current period.
pub fn Period::left(self : Period, now : Int64) -> Int32 {
  self.state = self.rolled(self.state, now)
  if self.state.used >= self.quota {
    0
  } else {
    self.quota - self.state.used
  }
}

///|
/// How long until the current period ends.
pub fn Period::next(self : Period, now : Int64) -> @moondate.Span {
  self.state = self.rolled(self.state, now)
  match self.state.start {
    Some(start) => { nanos: start + self.period - now, }
    None => @moondate.Span::new()
  }
}

///|
/// Return an IETF `RateLimit`-aligned snapshot of the fixed period at `now`.
pub fn Period::snapshot(self : Period, now : Int64) -> QuotaSnapshot {
  let remaining = self.left(now)
  let reset_after = self.next(now)
  let retry_after = if remaining > 0 {
    @moondate.Span::new()
  } else {
    reset_after
  }
  { limit: self.quota, remaining, reset_after, retry_after, }
}

///|
/// A count with a ceiling: the concurrency limit a server puts on itself.
pub struct Gate {
  limit : Int32
  mut held : Int32
}

///|
/// A gate that nothing has entered.
///
/// # Parameters
/// - `limit` : how many calls may be inside at once; zero or less means no ceiling
pub fn Gate::new(limit : Int32) -> Gate {
  { limit, held: 0, }
}

///|
/// Whether there is room, taking it if there is.
pub fn Gate::enter(self : Gate) -> Bool {
  if self.limit > 0 && self.held >= self.limit {
    return false
  }
  self.held = self.held + 1
  true
}

///|
/// Give the room back.
pub fn Gate::leave(self : Gate) -> Unit {
  if self.held > 0 {
    self.held = self.held - 1
  }
}

///|
/// How many are inside.
pub fn Gate::held(self : Gate) -> Int32 {
  self.held
}
