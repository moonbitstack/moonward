// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
priv suberror SampleErr {
  BadInput
  RateHit
  NetDown
}

///|
impl ErrorClassified for SampleErr with fn error_class(self) {
  match self {
    BadInput => Refused
    RateHit => Exceeded
    NetDown => Broken
  }
}

///|
fn sample_class(s : SampleErr) -> ErrorClass {
  ErrorClassified::error_class(s)
}

///|
fn classify_sample(e : Error) -> ErrorClass {
  match e {
    SampleErr::BadInput => sample_class(SampleErr::BadInput)
    SampleErr::RateHit => sample_class(SampleErr::RateHit)
    SampleErr::NetDown => sample_class(SampleErr::NetDown)
    Unavailable => Unavailable.error_class()
    _ => Refused
  }
}

///|
test "ErrorClass semilattice laws (idempotent, commutative, associative)" {
  let all : Array[ErrorClass] = [Refused, Exceeded, Broken]
  for a in all {
    assert_eq(a.join(a), a)
    for b in all {
      assert_eq(a.join(b), b.join(a))
      for c in all {
        assert_eq(a.join(b).join(c), a.join(b.join(c)))
      }
    }
  }
  assert_eq(Refused.join(Exceeded), Exceeded)
  assert_eq(Exceeded.join(Broken), Broken)
  assert_eq(Refused.join(Broken), Broken)
}

///|
test "ErrorClass predicates, status codes, Show, and JSON round-trip" {
  assert_false(Refused.should_retry())
  assert_true(Exceeded.should_retry())
  assert_true(Broken.should_retry())

  assert_false(Refused.triggers_backpressure())
  assert_true(Exceeded.triggers_backpressure())
  assert_false(Broken.triggers_backpressure())

  assert_false(Refused.trips_breaker())
  assert_false(Exceeded.trips_breaker())
  assert_true(Broken.trips_breaker())

  assert_true(Refused.acceptable())
  assert_true(Exceeded.acceptable())
  assert_false(Broken.acceptable())

  assert_eq(Refused.http_status(), 400)
  assert_eq(Exceeded.http_status(), 429)
  assert_eq(Broken.http_status(), 503)

  assert_eq(Refused.grpc_code(), 3)
  assert_eq(Exceeded.grpc_code(), 8)
  assert_eq(Broken.grpc_code(), 14)

  assert_eq(ErrorClass::of_http_status(429), Exceeded)
  assert_eq(ErrorClass::of_http_status(502), Broken)
  assert_eq(ErrorClass::of_http_status(404), Refused)

  assert_eq(ErrorClass::of_grpc_code(8), Exceeded)
  assert_eq(ErrorClass::of_grpc_code(14), Broken)
  assert_eq(ErrorClass::of_grpc_code(3), Refused)

  assert_eq(Unavailable.error_class(), Broken)

  for c in ([Refused, Exceeded, Broken] : Array[ErrorClass]) {
    let j = c.to_json()
    let decoded : ErrorClass = @json.from_json(j)
    assert_eq(decoded, c)
    assert_true(!c.to_string().is_empty())
  }
}

///|
test "Backoff::retry stops on Refused and retries Broken/Exceeded with recorded delays" {
  let policy = { ..backoff, attempts: 3, jitter: Rigid, }

  // Refused must stop on the first attempt with zero sleeps.
  let mut refused_calls = 0
  let refused_sleeps : Array[Int64] = []
  let r1 : Result[Int32, Error] = Ok(
    policy.retry(
      _attempt => {
        refused_calls = refused_calls + 1
        raise SampleErr::BadInput
      },
      classify_sample,
      sleep=fn(s) { refused_sleeps.push(s.nanos) },
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(r1 is Err(_))
  assert_eq(refused_calls, 1)
  assert_eq(refused_sleeps.length(), 0)

  // Broken retries until success on attempt 2 (3rd call, index 2).
  let mut broken_calls = 0
  let broken_sleeps : Array[Int64] = []
  let ok_val = policy.retry(
    attempt => {
      broken_calls = broken_calls + 1
      if attempt < 2 {
        raise SampleErr::NetDown
      }
      42
    },
    classify_sample,
    sleep=fn(s) { broken_sleeps.push(s.nanos) },
  )
  assert_eq(ok_val, 42)
  assert_eq(broken_calls, 3)
  assert_eq(broken_sleeps, [100_000_000L, 200_000_000L])

  // Exceeded exhausts attempts and raises.
  let mut exc_calls = 0
  let exc_sleeps : Array[Int64] = []
  let r3 : Result[Int32, Error] = Ok(
    policy.retry(
      _ => {
        exc_calls = exc_calls + 1
        raise SampleErr::RateHit
      },
      classify_sample,
      sleep=fn(s) { exc_sleeps.push(s.nanos) },
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(r3 is Err(_))
  assert_eq(exc_calls, 3)
  assert_eq(exc_sleeps.length(), 2)
}

///|
test "Breaker::call_classified ignores Refused/Exceeded and trips on Broken" {
  let br = Breaker::new(now=0L)
  let clock = () => 10_000L

  // 10 Refused and Exceeded errors must not raise the drop ratio.
  for _ in 0..<10 {
    let _ : Result[Unit, Error] = Ok(
      br.call_classified(
        clock,
        0.0,
        () => raise SampleErr::BadInput,
        classify_sample,
      ),
    ) catch {
      e => Err(e)
    }
    let _ : Result[Unit, Error] = Ok(
      br.call_classified(
        clock,
        0.0,
        () => raise SampleErr::RateHit,
        classify_sample,
      ),
    ) catch {
      e => Err(e)
    }
  }
  assert_eq(br.ratio(10_000L), 0.0)

  // Repeated Broken errors trip the breaker and raise drop ratio > 0.
  for _ in 0..<25 {
    let _ : Result[Unit, Error] = Ok(
      br.call_classified(
        clock,
        0.0,
        () => raise SampleErr::NetDown,
        classify_sample,
      ),
    ) catch {
      e => Err(e)
    }
  }
  assert_true(br.ratio(10_000L) > 0.0)
}
