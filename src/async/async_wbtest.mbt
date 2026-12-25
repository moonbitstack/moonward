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
