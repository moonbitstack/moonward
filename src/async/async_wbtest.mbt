// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
priv suberror Fault {
  BadInput
  TempDown
}

///|
fn classify(e : Error) -> @moonward.ErrorClass {
  match e {
    Fault::BadInput => @moonward.Refused
    _ => @moonward.Broken
  }
}

///|
async test "retry aborts immediately on Refused without sleeping" {
  let calls = Ref(0)
  let sleeps : Array[Int64] = []
  let res : Result[Int32, Error] = Ok(
    retry(
      @moonward.backoff,
      () => {
        calls.val = calls.val + 1
        raise Fault::BadInput
      },
      classify,
      sleep=fn(d) { sleeps.push(d.nanos) },
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(res is Err(Fault::BadInput))
  assert_eq(calls.val, 1)
  assert_eq(sleeps.length(), 0)
}

///|
async test "retry retries Broken errors and records delays" {
  let calls = Ref(0)
  let sleeps : Array[Int64] = []
  let policy = @moonward.Backoff::new(
    base=@moondate.Span::new(millis=10L),
    factor=2.0,
    cap=@moondate.Span::new(millis=100L),
    attempts=3,
    jitter=@moonward.Rigid,
  )
  let val = retry(
    policy,
    () => {
      calls.val = calls.val + 1
      if calls.val < 3 {
        raise Fault::TempDown
      }
      42
    },
    classify,
    sleep=fn(d) { sleeps.push(d.nanos) },
  )
  assert_eq(val, 42)
  assert_eq(calls.val, 3)
  assert_eq(sleeps, [10_000_000L, 20_000_000L])
}

///|
async test "retry_schedule follows composable Schedule" {
  let calls = Ref(0)
  let sleeps : Array[Int64] = []
  let sched : @moonward.Schedule[@moonward.ErrorClass, Int32] = @moonward.Schedule::recurs(
      2,
    ) &
    @moonward.Schedule::spaced(@moondate.Span::new(millis=5L))
  let val = retry_schedule(
    sched,
    now=fn() { 0L },
    () => {
      calls.val = calls.val + 1
      if calls.val < 3 {
        raise Fault::TempDown
      }
      7
    },
    classify,
    sleep=fn(d) { sleeps.push(d.nanos) },
  )
  assert_eq(val, 7)
  assert_eq(calls.val, 3)
  assert_eq(sleeps, [5_000_000L, 5_000_000L])
}

///|
async test "AsyncGate releases permit even when op raises" {
  let gate = AsyncGate::new(1)
  let res : Result[Int32?, Error] = Ok(
    gate.try_with_permit(() => {
      assert_eq(gate.flying(), 1)
      raise Fault::TempDown
    }),
  ) catch {
    e => Err(e)
  }
  assert_true(res is Err(Fault::TempDown))
  assert_eq(gate.flying(), 0)
  let ok = gate.try_with_permit(fn() { 99 })
  assert_eq(ok, Some(99))
}

///|
async test "with_deadline rejects expired and completes active" {
  let dl = @moonward.Deadline::start(@moondate.Span::new(millis=50L), 100L)
  let expired = with_deadline(dl, now=fn() { 100_000_000L }, fn() { 1 })
  assert_eq(expired, None)
  let active = with_deadline(dl, now=fn() { 100L }, fn() { 2 })
  assert_eq(active, Some(2))
}

///|
async test "AsyncGate::with_permit and AsyncLimiter::with_lease" {
  let gate = AsyncGate::new(
    1,
    max_waiters=2,
    max_wait=@moondate.Span::new(millis=50L),
  )
  let ok = gate.with_permit(fn() { 123 })
  assert_eq(ok, Some(123))
  assert_eq(gate.flying(), 0)
  assert_eq(gate.waiting(), 0)

  let lim = AsyncLimiter::new(@moonward.Limiter::new())
  let mut t = 0L
  let res = lim.with_lease(
    now=fn() {
      t = t + 1_000_000L
      t
    },
    fn() { 77 },
  )
  assert_eq(res, Some(77))
  assert_eq(lim.flying(), 0)
  // Refused error must be ignored without tripping or leaking flight.
  let refused_res : Result[Int32?, Error] = Ok(
    lim.with_lease(
      now=fn() {
        t = t + 1_000_000L
        t
      },
      () => raise Fault::BadInput,
      classify~,
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(refused_res is Err(Fault::BadInput))
  assert_eq(lim.flying(), 0)
}

///|
async test "hedge spawns backup on retryable failure and stops on Refused" {
  let budget = HedgeBudget::new(rate=10.0, burst=5.0, now=0L)
  let calls = Ref(0)
  let v = hedge(
    attempt => {
      calls.val = calls.val + 1
      if attempt == 0 {
        raise Fault::TempDown
      }
      99
    },
    classify,
    hedge_delay=@moondate.Span::new(millis=50L),
    max_hedges=1,
    now=fn() { 0L },
    budget~,
  )
  assert_eq(v, 99)
  assert_eq(calls.val, 2)

  // Refused fails fast without hedging.
  let refused_calls = Ref(0)
  let err : Result[Int32, Error] = Ok(
    hedge(
      _ => {
        refused_calls.val = refused_calls.val + 1
        raise Fault::BadInput
      },
      classify,
      hedge_delay=@moondate.Span::new(millis=50L),
      max_hedges=1,
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(err is Err(Fault::BadInput))
  assert_eq(refused_calls.val, 1)
}

///|
async test "BatchGather coalesces concurrent requests in order" {
  let batches = Ref(0)
  let gather : BatchGather[Int32, Int32] = BatchGather::new(
    fn(items) {
      batches.val = batches.val + 1
      items.map(fn(x) { x * 10 })
    },
    max_batch=3,
    linger=@moondate.Span::new(millis=10L),
  )
  let out : Array[Int32] = [0, 0, 0]
  @masync.with_task_group(group => {
    group.spawn_bg(() => out[0] = gather.submit(1))
    group.spawn_bg(() => out[1] = gather.submit(2))
    group.spawn_bg(() => out[2] = gather.submit(3))
  })
  assert_eq(out, [10, 20, 30])
  assert_eq(batches.val, 1)
}

///|
async test "WardLayer composes onion pipeline and WardConfig::resolve" {
  let cfg = WardConfig::resolve(concurrency=4, attempts=2)
  assert_eq(cfg.concurrency, 4)
  assert_eq(cfg.attempts, 2)
  let br = @moonward.StateBreaker::new()
  let gate = AsyncGate::new(2)
  let layer = WardLayer::new(x => {
      if x < 0 {
        raise Fault::BadInput
      }
      x + 1
    })
    .with_state_breaker(br, now=fn() { 0L }, classify~)
    .with_gate(gate)
    .with_deadline(@moondate.Span::new(seconds=1L), now=fn() { 0L })
    .with_fallback(fn(_, _) { -1 })
  assert_eq(layer.call(41), 42)
  assert_eq(layer.call(-5), -1)
}
