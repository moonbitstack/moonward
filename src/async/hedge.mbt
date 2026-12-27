// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Token-bucket budget capping speculative hedged backup requests so a broad
/// outage cannot amplify load on an already struggling backend.
pub struct HedgeBudget {
  bucket : @moonward.Bucket
  min_tokens : Double
}

///|
/// Create a `HedgeBudget` refilling at `rate` backup calls per second with
/// `burst` capacity (default: `10/s`, burst `10`).
pub fn HedgeBudget::new(
  rate~ : Double = 10.0,
  burst~ : Double = 10.0,
  now~ : Int64 = 0L,
) -> HedgeBudget {
  { bucket: @moonward.Bucket::new(rate, burst~, now~), min_tokens: 1.0, }
}

///|
/// Try to consume one hedge backup permit at `now`.
pub fn HedgeBudget::allow(self : HedgeBudget, now : Int64) -> Bool {
  self.bucket.take(now, n=self.min_tokens)
}

///|
/// Current remaining hedge tokens at `now`.
pub fn HedgeBudget::tokens(self : HedgeBudget, now : Int64) -> Double {
  self.bucket.tokens(now)
}

///|
/// Speculative tail-latency hedged execution (Dean & Barroso, CACM 2013).
///
/// Launches a primary call `op(0)`. If it has not completed within
/// `hedge_delay` (or fails with a retryable error `Exceeded | Broken`), a backup
/// call `op(1)` is launched (subject to `budget`). The first successful result
/// wins and remaining in-flight branches are cancelled. `Refused` errors fail
/// immediately without spawning backup calls.
pub async fn[R] hedge(
  op : async (Int32) -> R,
  classify : (Error) -> @moonward.ErrorClass,
  hedge_delay~ : @moondate.Span = @moondate.Span::new(millis=50L),
  max_hedges~ : Int32 = 1,
  now~ : () -> Int64 = fn() { 0L },
  budget? : HedgeBudget,
) -> R {
  if max_hedges <= 0 {
    return op(0)
  }
  let mut winner : R? = None
  let mut first_err : Error? = None
  let mut refused = false
  let done = @masync.Semaphore(1, initial_value=0)
  let mut active = 0
  let mut launched = 0
  let finish_ok = fn(v : R) {
    if winner is None {
      winner = Some(v)
    }
    done.release()
  }
  let finish_err = fn(e : Error) {
    if !classify(e).should_retry() {
      refused = true
      first_err = Some(e)
    } else if first_err is None {
      first_err = Some(e)
    }
    done.release()
  }
  let delay_ms = (hedge_delay.nanos / 1_000_000L).to_int()
  let mut primary_done = false
  let mut res_err : Error? = None
  @masync.with_task_group(group => {
    // Launch primary attempt.
    active = active + 1
    launched = launched + 1
    group.spawn_bg(no_wait=true, () => {
      let r : Result[R, Error] = Ok(op(0)) catch { e => Err(e) }
      primary_done = true
      match r {
        Ok(v) => finish_ok(v)
        Err(e) => finish_err(e)
      }
    })
    // Helper to launch a backup attempt if within max_hedges and budget.
    let try_spawn_backup = () => {
      if winner is None && !refused && launched <= max_hedges {
        let allow_backup = match budget {
          Some(b) => b.allow(now())
          None => true
        }
        if allow_backup {
          let attempt = launched
          launched = launched + 1
          active = active + 1
          group.spawn_bg(no_wait=true, () => {
            let r : Result[R, Error] = Ok(op(attempt)) catch { e => Err(e) }
            match r {
              Ok(v) => finish_ok(v)
              Err(e) => finish_err(e)
            }
          })
        }
      }
    }
    // Wait up to hedge_delay for primary; spawn backup attempts on timeout or retryable failure.
    while winner is None && !refused && active > 0 {
      let can_hedge = launched <= max_hedges
      if !primary_done && can_hedge && delay_ms > 0 {
        match @masync.with_timeout_opt(delay_ms, () => done.acquire()) {
          Some(_) => {
            active = active - 1
            try_spawn_backup()
          }
          None => try_spawn_backup()
        }
      } else {
        done.acquire()
        active = active - 1
        try_spawn_backup()
      }
    }
  }) catch {
    e => res_err = Some(e)
  }
  match winner {
    Some(v) => v
    None =>
      match first_err {
        Some(e) => raise e
        None =>
          match res_err {
            Some(e) => raise e
            None => raise @moonward.Unavailable
          }
      }
  }
}
