// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Async concurrency gate wrapping [`@moonward.Gate`] with `defer`-safe
/// permit release and optional bounded FIFO waiting queue.
pub struct AsyncGate {
  inner : @moonward.Gate
  max_waiters : Int32
  max_wait : @moondate.Span
  mut waiters : Int32
  queue : Array[@masync.Semaphore]
}

///|
/// Create an async gate allowing up to `limit` concurrent calls (`<= 0` means
/// unbounded).
///
/// # Parameters
/// - `limit` : max concurrent permits in flight
/// - `max_waiters` : max queued callers waiting for a permit (`0` fails fast)
/// - `max_wait` : max time a queued caller waits before timing out
pub fn AsyncGate::new(
  limit : Int32,
  max_waiters~ : Int32 = 0,
  max_wait~ : @moondate.Span = @moondate.Span::new(),
) -> AsyncGate {
  {
    inner: @moonward.Gate::new(limit),
    max_waiters: if max_waiters < 0 {
      0
    } else {
      max_waiters
    },
    max_wait,
    waiters: 0,
    queue: [],
  }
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
/// Number of calls currently queued waiting for a permit.
pub fn AsyncGate::waiting(self : AsyncGate) -> Int32 {
  self.waiters
}

///|
fn AsyncGate::release_and_wake(self : AsyncGate) -> Unit {
  if self.queue.length() > 0 {
    let next = self.queue.remove(0)
    next.release()
  } else {
    self.inner.leave()
  }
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
  defer self.release_and_wake()
  Some(op())
}

///|
/// Acquire a permit with FIFO queuing up to `max_waiters` and `max_wait`.
///
/// Returns `None` when the wait queue is full or the caller times out waiting.
/// Guaranteed to release or hand off the permit via `defer` even if `op` raises.
pub async fn[R] AsyncGate::with_permit(
  self : AsyncGate,
  op : async () -> R,
  max_wait? : @moondate.Span,
) -> R? {
  if self.inner.enter() {
    defer self.release_and_wake()
    return Some(op())
  }
  if self.waiters >= self.max_waiters {
    return None
  }
  let wait_span = match max_wait {
    Some(w) => w
    None => self.max_wait
  }
  let sem = @masync.Semaphore(1, initial_value=0)
  self.waiters = self.waiters + 1
  self.queue.push(sem)
  let acquired = if wait_span.nanos > 0L {
    let ms = (wait_span.nanos / 1_000_000L).to_int()
    if ms <= 0 {
      false
    } else {
      match @masync.with_timeout_opt(ms, () => sem.acquire()) {
        Some(_) => true
        None => false
      }
    }
  } else {
    sem.acquire()
    true
  }
  self.waiters = self.waiters - 1
  if !acquired {
    self.queue.retain(item => !physical_equal(item, sem))
    return None
  }
  defer self.release_and_wake()
  Some(op())
}

///|
/// Async wrapper over [`@moonward.Limiter`] that settles every lease via
/// `defer` and excludes `Refused` errors from latency/drop feedback.
pub struct AsyncLimiter {
  inner : @moonward.Limiter
}

///|
/// Wrap an adaptive [`@moonward.Limiter`] for async use.
pub fn AsyncLimiter::new(inner : @moonward.Limiter) -> AsyncLimiter {
  { inner, }
}

///|
/// Current adaptive concurrency limit.
pub fn AsyncLimiter::limit(self : AsyncLimiter) -> Int32 {
  self.inner.limit()
}

///|
/// Calls currently in flight.
pub fn AsyncLimiter::flying(self : AsyncLimiter) -> Int32 {
  self.inner.flying()
}

///|
/// Run `op` under an adaptive concurrency lease.
///
/// Returns `None` when the limiter is at capacity. On completion:
/// - `Ok` calls `lease.pass(now())`
/// - `Err(e)` where `classify(e)` is `Refused` calls `lease.ignore()`
/// - `Err(e)` where `classify(e)` is `Exceeded | Broken` calls `lease.fail(now())`
pub async fn[R] AsyncLimiter::with_lease(
  self : AsyncLimiter,
  now~ : () -> Int64,
  op : async () -> R,
  classify~ : (Error) -> @moonward.ErrorClass = fn(_) { Broken },
) -> R? {
  guard self.inner.acquire(now()) is Some(lease) else { return None }
  let mut settled = false
  defer (if !settled { lease.ignore() })
  let res : Result[R, Error] = Ok(op()) catch { e => Err(e) }
  settled = true
  match res {
    Ok(v) => {
      lease.pass(now())
      Some(v)
    }
    Err(e) => {
      match classify(e) {
        Refused => lease.ignore()
        Exceeded | Broken => lease.fail(now())
      }
      raise e
    }
  }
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
