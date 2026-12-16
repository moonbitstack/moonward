// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Tri-state error classification algebra unifying retries, backpressure,
/// circuit breaking, and gateway status mapping across MoonStack.
///
/// The ordering `Refused < Exceeded < Broken` forms an upper-semilattice under
/// [`ErrorClass::join`]:
/// - `Refused` : caller/contract error; never retry, never trip breaker (`400`, gRPC `3`).
/// - `Exceeded`: quota/rate/concurrency limit; backpressure + retryable (`429`, gRPC `8`).
/// - `Broken`  : transient I/O or backend failure; trip breaker + retryable (`503`, gRPC `14`).
#derive(Eq, Compare, Hash, Debug)
pub(all) enum ErrorClass {
  Refused
  Exceeded
  Broken
}

///|
pub impl Show for ErrorClass with fn output(self, logger) {
  match self {
    Refused => logger.write_string("Refused")
    Exceeded => logger.write_string("Exceeded")
    Broken => logger.write_string("Broken")
  }
}

///|
pub extend ErrorClass with Show::{output, to_string}

///|
pub impl ToJson for ErrorClass with fn to_json(self) {
  match self {
    Refused => Json::string("Refused")
    Exceeded => Json::string("Exceeded")
    Broken => Json::string("Broken")
  }
}

///|
pub extend ErrorClass with ToJson::{to_json}

///|
pub impl @json.FromJson for ErrorClass with fn from_json(json, path) {
  match json {
    String("Refused") => Refused
    String("Exceeded") => Exceeded
    String("Broken") => Broken
    _ =>
      raise @json.JsonDecodeError(
        (path, "ErrorClass::from_json: expected Refused, Exceeded, or Broken"),
      )
  }
}

///|
/// Open contract implemented by domain error types to participate in
/// classification-aware retries, breakers, and gateway status mapping.
pub(open) trait ErrorClassified {
  fn error_class(Self) -> ErrorClass
}

///|
pub impl ErrorClassified for Unavailable with fn error_class(_self) {
  Broken
}

///|
pub extend Unavailable with ErrorClassified::{error_class}

///|
fn ErrorClass::rank(self : ErrorClass) -> Int32 {
  match self {
    Refused => 0
    Exceeded => 1
    Broken => 2
  }
}

///|
/// Upper-semilattice join (`Broken` > `Exceeded` > `Refused`).
pub fn ErrorClass::join(self : ErrorClass, other : ErrorClass) -> ErrorClass {
  if self.rank() >= other.rank() {
    self
  } else {
    other
  }
}

///|
/// Whether an error of this class is safe to retry.
pub fn ErrorClass::should_retry(self : ErrorClass) -> Bool {
  match self {
    Refused => false
    Exceeded | Broken => true
  }
}

///|
/// Whether an error of this class signals downstream overload / backpressure.
pub fn ErrorClass::triggers_backpressure(self : ErrorClass) -> Bool {
  match self {
    Exceeded => true
    Refused | Broken => false
  }
}

///|
/// Whether an error of this class counts as a service failure for `Breaker`.
pub fn ErrorClass::trips_breaker(self : ErrorClass) -> Bool {
  match self {
    Broken => true
    Refused | Exceeded => false
  }
}

///|
/// Complement of [`ErrorClass::trips_breaker`], ready for `Breaker::call`.
pub fn ErrorClass::acceptable(self : ErrorClass) -> Bool {
  !self.trips_breaker()
}

///|
/// Canonical HTTP status code for an `ErrorClass`.
pub fn ErrorClass::http_status(self : ErrorClass) -> Int32 {
  match self {
    Refused => 400
    Exceeded => 429
    Broken => 503
  }
}

///|
/// Canonical gRPC status code (`INVALID_ARGUMENT=3`, `RESOURCE_EXHAUSTED=8`,
/// `UNAVAILABLE=14`) for an `ErrorClass`.
pub fn ErrorClass::grpc_code(self : ErrorClass) -> Int32 {
  match self {
    Refused => 3
    Exceeded => 8
    Broken => 14
  }
}

///|
/// Map an HTTP status code to `ErrorClass`.
pub fn ErrorClass::of_http_status(code : Int32) -> ErrorClass {
  if code == 429 || code == 413 || code == 408 {
    Exceeded
  } else if code >= 500 && code < 600 {
    Broken
  } else {
    Refused
  }
}

///|
/// Map a gRPC status code to `ErrorClass`.
pub fn ErrorClass::of_grpc_code(code : Int32) -> ErrorClass {
  if code == 8 {
    Exceeded
  } else if code == 4 || code == 13 || code == 14 {
    Broken
  } else {
    Refused
  }
}

///|
/// Run `op` with deterministic `Backoff` retries governed by `classify`.
///
/// Stops immediately without sleeping when `classify(err).should_retry()` is
/// false or when `self.more(attempt)` is false.
#callsite(autofill(loc))
pub fn[T] Backoff::retry(
  self : Backoff,
  op : (Int32) -> T raise,
  classify : (Error) -> ErrorClass,
  sleep~ : (@moondate.Span) -> Unit = fn(_) { () },
  random~ : (Int32) -> Double = fn(_) { 0.0 },
  loc~ : SourceLoc,
) -> T raise {
  ignore(loc)
  let mut attempt = 0
  let mut previous = @moondate.Span::new()
  while true {
    let res : Result[T, Error] = Ok(op(attempt)) catch { e => Err(e) }
    match res {
      Ok(v) => return v
      Err(e) => {
        attempt = attempt + 1
        let cls = classify(e)
        if !cls.should_retry() || !self.more(attempt) {
          raise e
        }
        let wait = self.delay(attempt, random=random(attempt), previous~)
        sleep(wait)
        previous = wait
      }
    }
  }
  abort("unreachable")
}

///|
/// Run `op` through the `Breaker`, treating only `Broken` errors as breaker
/// failures while letting `Refused` and `Exceeded` pass without tripping.
#callsite(autofill(loc))
pub fn[T] Breaker::call_classified(
  self : Breaker,
  now : () -> Int64,
  roll : Double,
  op : () -> T raise,
  classify : (Error) -> ErrorClass,
  fallback? : (Error) -> T raise,
  loc~ : SourceLoc,
) -> T raise {
  self.call(
    now,
    roll,
    op,
    acceptable=fn(e) { classify(e).acceptable() },
    fallback?,
    loc~,
  )
}
