// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Combined resilience configuration for [`WardLayer`].
#derive(Eq, Debug)
pub(all) struct WardConfig {
  /// Optional deadline budget applied to the outer call (`0` disables timeout).
  timeout : @moondate.Span
  /// Maximum concurrent in-flight calls (`<= 0` disables gate).
  concurrency : Int32
  /// Maximum queued callers waiting on the gate.
  max_waiters : Int32
  /// Optional hedge delay for speculative backup requests (`0` disables hedging).
  hedge_delay : @moondate.Span
  /// Maximum retry attempts (`1` disables retries).
  attempts : Int32
}

///|
pub extend WardConfig with Debug::{to_repr}

///|
pub extend WardConfig with Eq::{not_equal, equal}

///|
/// Default preset for [`WardConfig`].
pub let ward_config : WardConfig = {
  timeout: @moondate.Span::new(seconds=5L),
  concurrency: 0,
  max_waiters: 0,
  hedge_delay: @moondate.Span::new(),
  attempts: 1,
}

///|
/// Resolve a `WardConfig` policy against flat overrides using `@moonknob`.
#callsite(autofill(loc))
pub fn WardConfig::resolve(
  base~ : WardConfig = ward_config,
  timeout? : @moondate.Span,
  concurrency? : Int32,
  max_waiters? : Int32,
  hedge_delay? : @moondate.Span,
  attempts? : Int32,
  wins~ : @moonknob.Wins = Extra,
  clash~ : @moonknob.OnClash[WardConfig] = Ignore,
  loc~ : SourceLoc,
) -> WardConfig {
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
  let next_timeout = match timeout {
    Some(v) if pick("timeout", true) => v
    _ => base.timeout
  }
  let next_concurrency = match concurrency {
    Some(v) if pick("concurrency", true) => v
    _ => base.concurrency
  }
  let next_max_waiters = match max_waiters {
    Some(v) if pick("max_waiters", true) => v
    _ => base.max_waiters
  }
  let next_hedge_delay = match hedge_delay {
    Some(v) if pick("hedge_delay", true) => v
    _ => base.hedge_delay
  }
  let next_attempts = match attempts {
    Some(v) if pick("attempts", true) => v
    _ => base.attempts
  }
  let merged : WardConfig = {
    timeout: next_timeout,
    concurrency: next_concurrency,
    max_waiters: next_max_waiters,
    hedge_delay: next_hedge_delay,
    attempts: next_attempts,
  }
  clash.settle(
    base,
    merged,
    names,
    "WardConfig::resolve: base and arguments",
    loc~,
  )
}

///|
/// Kleisli onion resilience decorator (`Deadline -> Shedder -> Permit ->
/// AsyncGate/AsyncLimiter -> Breaker/StateBreaker -> Retry/Hedge -> Fallback`).
pub struct WardLayer[Req, Res] {
  run : async (Req) -> Res
}

///|
/// Create a base [`WardLayer`] wrapping a raw async handler.
pub fn[Req, Res] WardLayer::new(
  service : async (Req) -> Res,
) -> WardLayer[Req, Res] {
  { run: service, }
}

///|
/// Invoke the composed resilience pipeline on `req`.
pub async fn[Req, Res] WardLayer::call(
  self : WardLayer[Req, Res],
  req : Req,
) -> Res {
  (self.run)(req)
}

///|
/// Wrap with a per-call [`@moonward.Deadline`] budget.
pub fn[Req, Res] WardLayer::with_deadline(
  self : WardLayer[Req, Res],
  budget : @moondate.Span,
  now~ : () -> Int64,
) -> WardLayer[Req, Res] {
  let inner = self.run
  {
    run: async fn(req) {
      let dl = @moonward.Deadline::start(budget, now())
      match with_deadline(dl, now~, () => inner(req)) {
        Some(v) => v
        None => raise @moonward.Unavailable
      }
    },
  }
}

///|
/// Wrap with an adaptive [`@moonward.Shedder`].
pub fn[Req, Res] WardLayer::with_shedder(
  self : WardLayer[Req, Res],
  shedder : @moonward.Shedder,
  now~ : () -> Int64,
  cpu~ : () -> Int32,
) -> WardLayer[Req, Res] {
  let inner = self.run
  {
    run: async fn(req) {
      guard shedder.allow(now(), cpu()) is Some(ticket) else {
        raise @moonward.Unavailable
      }
      let res : Result[Res, Error] = Ok(inner(req)) catch { e => Err(e) }
      match res {
        Ok(v) => {
          ticket.pass(now())
          v
        }
        Err(e) => {
          ticket.fail()
          raise e
        }
      }
    },
  }
}

///|
/// Wrap with a synchronous [`@moonward.Permit`] (e.g. `Bucket`, `Gcra`, `Chained`).
pub fn[Req, Res] WardLayer::with_permit(
  self : WardLayer[Req, Res],
  permit : &@moonward.Permit,
  now~ : () -> Int64,
) -> WardLayer[Req, Res] {
  let inner = self.run
  {
    run: async fn(req) {
      if !permit.acquire(now()) {
        raise @moonward.Unavailable
      }
      inner(req)
    },
  }
}

///|
/// Wrap with an [`AsyncGate`] bulkhead.
pub fn[Req, Res] WardLayer::with_gate(
  self : WardLayer[Req, Res],
  gate : AsyncGate,
) -> WardLayer[Req, Res] {
  let inner = self.run
  {
    run: async fn(req) {
      match gate.with_permit(() => inner(req)) {
        Some(v) => v
        None => raise @moonward.Unavailable
      }
    },
  }
}

///|
/// Wrap with an [`AsyncLimiter`] adaptive concurrency controller.
pub fn[Req, Res] WardLayer::with_limiter(
  self : WardLayer[Req, Res],
  limiter : AsyncLimiter,
  now~ : () -> Int64,
  classify~ : (Error) -> @moonward.ErrorClass = fn(_) { Broken },
) -> WardLayer[Req, Res] {
  let inner = self.run
  {
    run: async fn(req) {
      match limiter.with_lease(now~, () => inner(req), classify~) {
        Some(v) => v
        None => raise @moonward.Unavailable
      }
    },
  }
}

///|
/// Wrap with a classic three-state [`@moonward.StateBreaker`].
pub fn[Req, Res] WardLayer::with_state_breaker(
  self : WardLayer[Req, Res],
  breaker : @moonward.StateBreaker,
  now~ : () -> Int64,
  classify~ : (Error) -> @moonward.ErrorClass = fn(_) { Broken },
) -> WardLayer[Req, Res] {
  let inner = self.run
  {
    run: async fn(req) {
      let start = now()
      if !breaker.allow(start) {
        raise @moonward.Unavailable
      }
      let res : Result[Res, Error] = Ok(inner(req)) catch { e => Err(e) }
      let dur : @moondate.Span = { nanos: now() - start, }
      match res {
        Ok(v) => {
          breaker.record(now(), dur, false)
          v
        }
        Err(e) => {
          breaker.record_class(now(), dur, classify(e))
          raise e
        }
      }
    },
  }
}

///|
/// Wrap with an SRE probabilistic [`@moonward.Breaker`].
pub fn[Req, Res] WardLayer::with_breaker(
  self : WardLayer[Req, Res],
  breaker : @moonward.Breaker,
  now~ : () -> Int64,
  roll~ : () -> Double = fn() { 0.5 },
  classify~ : (Error) -> @moonward.ErrorClass = fn(_) { Broken },
) -> WardLayer[Req, Res] {
  let inner = self.run
  {
    run: async fn(req) {
      guard breaker.allow(now(), roll()) is Some(promise) else {
        raise @moonward.Unavailable
      }
      let res : Result[Res, Error] = Ok(inner(req)) catch { e => Err(e) }
      match res {
        Ok(v) => {
          promise.pass(now())
          v
        }
        Err(e) => {
          if classify(e).trips_breaker() {
            promise.fail(now())
          } else {
            promise.pass(now())
          }
          raise e
        }
      }
    },
  }
}

///|
/// Wrap with [`@moonward.Backoff`] retry logic.
pub fn[Req, Res] WardLayer::with_retry(
  self : WardLayer[Req, Res],
  backoff : @moonward.Backoff,
  classify : (Error) -> @moonward.ErrorClass,
  random~ : (Int32) -> Double = fn(_) { 0.5 },
  sleep? : async (@moondate.Span) -> Unit,
) -> WardLayer[Req, Res] {
  let inner = self.run
  {
    run: async fn(req) {
      retry(backoff, () => inner(req), classify, random~, sleep?)
    },
  }
}

///|
/// Wrap with speculative [`hedge`] execution.
pub fn[Req, Res] WardLayer::with_hedge(
  self : WardLayer[Req, Res],
  classify : (Error) -> @moonward.ErrorClass,
  hedge_delay~ : @moondate.Span = @moondate.Span::new(millis=50L),
  max_hedges~ : Int32 = 1,
  now~ : () -> Int64 = fn() { 0L },
  budget? : HedgeBudget,
) -> WardLayer[Req, Res] {
  let inner = self.run
  {
    run: async fn(req) {
      hedge(_ => inner(req), classify, hedge_delay~, max_hedges~, now~, budget?)
    },
  }
}

///|
/// Wrap with a fallback response handler executed when the inner layer raises.
pub fn[Req, Res] WardLayer::with_fallback(
  self : WardLayer[Req, Res],
  fallback : (Req, Error) -> Res,
) -> WardLayer[Req, Res] {
  let inner = self.run
  { run: async fn(req) { inner(req) catch { e => fallback(req, e) } }, }
}
