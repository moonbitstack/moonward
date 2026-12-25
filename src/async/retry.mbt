// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Sleep for `span` using the caller's injected `sleep` hook or `@masync.sleep`.
async fn sleep_span(
  span : @moondate.Span,
  sleep : (async (@moondate.Span) -> Unit)?,
) -> Unit {
  match sleep {
    Some(hook) => hook(span)
    None => {
      let ms = (span.nanos / 1_000_000L).to_int()
      if ms > 0 {
        @masync.sleep(ms)
      }
    }
  }
}

///|
/// Run an asynchronous `op` with deterministic `Backoff` retries governed by
/// `classify`.
///
/// Stops immediately without sleeping when `classify(err).should_retry()` is
/// false (`Refused`) or when `backoff.more(attempt)` is false.
pub async fn[R] retry(
  backoff : @moonward.Backoff,
  op : async () -> R,
  classify : (Error) -> @moonward.ErrorClass,
  random~ : (Int32) -> Double = fn(_) { 0.5 },
  sleep? : async (@moondate.Span) -> Unit,
) -> R {
  let mut attempt = 0
  let mut previous = @moondate.Span::new()
  while true {
    let res : Result[R, Error] = Ok(op()) catch { e => Err(e) }
    match res {
      Ok(v) => return v
      Err(e) => {
        attempt = attempt + 1
        let cls = classify(e)
        if !cls.should_retry() || !backoff.more(attempt) {
          raise e
        }
        let wait = backoff.delay(attempt, random=random(attempt), previous~)
        sleep_span(wait, sleep)
        previous = wait
      }
    }
  }
  abort("unreachable")
}

///|
/// Run an asynchronous `op` governed by a composable [`@moonward.Schedule`].
///
/// Stops immediately without sleeping on `Refused` errors or when the schedule
/// returns `cont == false`.
pub async fn[R, Out] retry_schedule(
  schedule : @moonward.Schedule[@moonward.ErrorClass, Out],
  now~ : () -> Int64,
  op : async () -> R,
  classify : (Error) -> @moonward.ErrorClass,
  random~ : (Int32) -> Double = fn(_) { 0.5 },
  sleep? : async (@moondate.Span) -> Unit,
) -> R {
  let runner = schedule.start(now=now())
  let mut step_idx = 0
  while true {
    let res : Result[R, Error] = Ok(op()) catch { e => Err(e) }
    match res {
      Ok(v) => return v
      Err(e) => {
        let cls = classify(e)
        if !cls.should_retry() {
          raise e
        }
        let dec = runner.next(cls, now=now(), random=random(step_idx))
        if !dec.cont {
          raise e
        }
        sleep_span(dec.delay, sleep)
        step_idx = step_idx + 1
      }
    }
  }
  abort("unreachable")
}
