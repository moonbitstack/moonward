// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// A token bucket: `rate` tokens accrue per second up to `burst`, and each request
/// takes one.
///
/// It is the rate limiter that allows a burst after a quiet period, which is what
/// a limit on a human-facing API wants — nobody should be refused for making two
/// requests in the same second after an hour of making none.
///
/// Time is nanoseconds from the caller's clock, as everywhere in this package.
pub struct Bucket {
  rate : Double
  burst : Double
  mut state : Tokens
}

///|
/// What a bucket holds at one instant: the tokens, and when they were last
/// brought up to date.
///
/// This is the bucket apart from its policy and its clock, which is what two
/// processes sharing one allowance have to agree on. See [`Bucket::step`].
#derive(Eq, Debug)
pub(all) struct Tokens {
  /// How many tokens are in the bucket.
  tokens : Double
  /// The clock reading `tokens` was brought up to date at.
  at : Int64
}

///|
pub extend Tokens with Debug::{to_repr}

///|
pub extend Tokens with Eq::{not_equal, equal}

///|
/// What one call gets: whether it may go ahead, what the bucket holds afterwards,
/// and how long a refused call has to wait.
#derive(Eq, Debug)
pub(all) struct Grant {
  /// Whether the call may go ahead.
  granted : Bool
  /// The state to keep, whether the call went through or not.
  state : Tokens
  /// Zero when granted; otherwise how long until the same call would be granted.
  wait : @moondate.Span
}

///|
pub extend Grant with Debug::{to_repr}

///|
pub extend Grant with Eq::{not_equal, equal}

///|
/// A bucket that starts full, which is what lets the first burst through.
///
/// `rate` is tokens per second and `burst` is the most it will ever hold. A burst
/// smaller than one means nothing ever passes, so it is raised to one.
///
/// # Parameters
/// - `rate` : tokens accrued per second
/// - `burst` : the most the bucket will ever hold; with none given, the rate, and never under one
/// - `now` : the clock reading the bucket starts at, `0L` by default
pub fn Bucket::new(
  rate : Double,
  burst~ : Double = 0.0,
  now~ : Int64 = 0L,
) -> Bucket {
  let cap = if burst > 0.0 { burst } else if rate > 1.0 { rate } else { 1.0 }
  { rate, burst: cap, state: { tokens: cap, at: now, }, }
}

///|
/// The state a bucket that has seen no traffic is in at `now`: full, so the first
/// burst goes through.
///
/// This is what a shared store writes when the key is missing, which is the same
/// state [`Bucket::new`] starts from.
///
/// # Parameters
/// - `now` : the caller's clock reading, in nanoseconds
pub fn Bucket::opening(self : Bucket, now : Int64) -> Tokens {
  { tokens: self.burst, at: now, }
}

///|
/// Whether `n` tokens are available now, taking them if they are.
///
/// # Parameters
/// - `now` : the caller's clock reading, in nanoseconds
/// - `n` : how many tokens the call costs, one by default; a negative cost is taken as zero
pub fn Bucket::take(self : Bucket, now : Int64, n~ : Double = 1.0) -> Bool {
  let grant = self.step(self.state, now, n~)
  self.state = grant.state
  grant.granted
}

///|
/// How long until `n` tokens would be available, without taking them.
///
/// Zero when they are available now. This is what a caller sleeps for rather than
/// spinning, and what a `Retry-After` header is computed from.
///
/// # Parameters
/// - `now` : the caller's clock reading, in nanoseconds
/// - `n` : how many tokens are wanted, one by default
pub fn Bucket::next(
  self : Bucket,
  now : Int64,
  n~ : Double = 1.0,
) -> @moondate.Span {
  self.step(self.state, now, n~).wait
}

///|
/// How many tokens are in the bucket, for a caller that reports its own headroom.
///
/// # Parameters
/// - `now` : the caller's clock reading, in nanoseconds
pub fn Bucket::tokens(self : Bucket, now : Int64) -> Double {
  self.step(self.state, now, n=0.0).state.tokens
}

///|
/// Answer one call against `state` at `now`, leaving the bucket untouched.
///
/// This is the whole of the arithmetic, and the seam for a bucket shared by
/// several processes: read the state out of the store — [`Bucket::opening`] when
/// the key is missing — ask here, and write `grant.state` back only if the stored
/// value has not changed in between; on a clash, read again and ask again.
///
/// # Parameters
/// - `state` : the bucket's state as the store has it
/// - `now` : the caller's clock reading, in nanoseconds
/// - `n` : how many tokens the call costs, one by default; a negative cost is taken as zero
pub fn Bucket::step(
  self : Bucket,
  state : Tokens,
  now : Int64,
  n~ : Double = 1.0,
) -> Grant {
  let n = if n < 0.0 { 0.0 } else { n }
  let mut tokens = state.tokens
  let mut at = state.at
  if now > at {
    let elapsed = (now - at).to_double() / 1.0e9
    tokens = tokens + elapsed * self.rate
    if tokens > self.burst {
      tokens = self.burst
    }
    at = now
  }
  let granted = tokens >= n
  if granted {
    tokens = tokens - n
  }
  let wait = if granted {
    @moondate.Span::new()
  } else if self.rate <= 0.0 {
    @moondate.Span::new(days=365L)
  } else {
    { nanos: ((n - tokens) / self.rate * 1.0e9).to_int64(), }
  }
  { granted, state: { tokens, at, }, wait, }
}

///|
/// Return an IETF `RateLimit`-aligned snapshot of the bucket at `now`.
pub fn Bucket::snapshot(self : Bucket, now : Int64) -> QuotaSnapshot {
  let grant = self.step(self.state, now, n=0.0)
  let rem = grant.state.tokens.floor().to_int()
  let limit = self.burst.floor().to_int()
  let missing = self.burst - grant.state.tokens
  let reset_after : @moondate.Span = if missing <= 0.0 || self.rate <= 0.0 {
    @moondate.Span::new()
  } else {
    { nanos: (missing / self.rate * 1.0e9).to_int64(), }
  }
  let retry_after = if rem >= 1 {
    @moondate.Span::new()
  } else {
    self.next(now)
  }
  { limit, remaining: if rem < 0 { 0 } else { rem }, reset_after, retry_after, }
}
