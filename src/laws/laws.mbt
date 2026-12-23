// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Token bucket refill clamped at capacity stays inside `[0, max_tokens]`.
pub fn law_bucket_refill_cap(
  tokens : Int32,
  added : Int32,
  max_tokens : Int32,
) -> Bool where {
  proof_require: tokens >= 0 &&
  added >= 0 &&
  max_tokens >= 0 &&
  tokens <= 100000 &&
  added <= 100000 &&
  max_tokens <= 100000,
  proof_ensure: res => res == true,
} {
  let next = if tokens + added > max_tokens {
    max_tokens
  } else {
    tokens + added
  }
  next >= 0 && next <= max_tokens
}

///|
/// Exponential backoff step clamped at `cap` is monotone and bounded.
pub fn law_backoff_bounded(
  delay : Int32,
  cap : Int32,
) -> Bool where {
  proof_require: delay >= 1 && delay <= 100000 && cap >= delay && cap <= 1000000,
  proof_ensure: res => res == true,
} {
  let next = if delay * 2 > cap { cap } else { delay * 2 }
  next >= delay && next <= cap
}
