// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Async concurrency gate wrapping [`@moonward.Gate`] with `defer`-safe
/// permit release so raised errors never leak slots.
pub struct AsyncGate {
  inner : @moonward.Gate
}

///|
/// Create an async gate allowing up to `limit` concurrent calls (`<= 0` means
/// unbounded).
pub fn AsyncGate::new(limit : Int32) -> AsyncGate {
  { inner: @moonward.Gate::new(limit), }
}

///|
/// Configured concurrency ceiling (`<= 0` means unbounded).
pub fn AsyncGate::limit(self : AsyncGate) -> Int32 {
  self.inner.limit
}

///|
/// Number of calls currently holding a permit.
pub fn AsyncGate::flying(self : AsyncGate) -> Int32 {
  self.inner.held()
}

///|
/// Acquire one permit, run `op`, and always release the permit via `defer`.
/// Returns `None` without calling `op` when the gate is already at capacity.
pub async fn[R] AsyncGate::try_with_permit(
  self : AsyncGate,
  op : async () -> R,
) -> R? {
  if !self.inner.enter() {
    return None
  }
  defer self.inner.leave()
  Some(op())
}

///|
/// Run `op` bounded by `deadline`, returning `None` if already expired or if
/// the remaining budget elapses before `op` finishes.
pub async fn[R] with_deadline(
  deadline : @moonward.Deadline,
  now~ : () -> Int64,
  op : async () -> R,
) -> R? {
  let t = now()
  if deadline.expired(t) {
    return None
  }
  match deadline.remaining(t) {
    None => Some(op())
    Some(rem) => {
      let ms = (rem.nanos / 1_000_000L).to_int()
      if ms <= 0 {
        None
      } else {
        @masync.with_timeout_opt(ms, op)
      }
    }
  }
}
