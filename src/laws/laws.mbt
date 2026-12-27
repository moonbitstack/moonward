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
/// Int64 nanosecond bucket refill is overflow-safe and stays within `[0, cap]`.
pub fn law_bucket_refill_i64(
  tokens : Int64,
  added : Int64,
  cap : Int64,
) -> Bool where {
  proof_require: tokens >= 0L &&
  added >= 0L &&
  cap >= 0L &&
  tokens <= 1_000_000_000_000L &&
  added <= 1_000_000_000_000L &&
  cap <= 1_000_000_000_000L,
  proof_ensure: res => res == true,
} {
  let sum = tokens + added
  let next = if sum > cap { cap } else { sum }
  sum >= tokens && next >= 0L && next <= cap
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

///|
/// Int64 nanosecond exponential backoff step is overflow-safe, monotone, and bounded.
pub fn law_backoff_bounded_i64(
  delay : Int64,
  cap : Int64,
) -> Bool where {
  proof_require: delay >= 1L &&
  delay <= 1_000_000_000_000L &&
  cap >= delay &&
  cap <= 10_000_000_000_000L,
  proof_ensure: res => res == true,
} {
  let doubled = delay * 2L
  let next = if doubled > cap { cap } else { doubled }
  next >= delay && next <= cap
}

///|
/// `ErrorClass::join` modeled as `max` on rank `{0, 1, 2}` satisfies idempotence,
/// commutativity, associativity, and absorption with top element `2` (`Broken`).
pub fn law_error_class_semilattice(
  a : Int32,
  b : Int32,
  c : Int32,
) -> Bool where {
  proof_require: a >= 0 && a <= 2 && b >= 0 && b <= 2 && c >= 0 && c <= 2,
  proof_ensure: res => res == true,
} {
  let aa = if a >= a { a } else { a }
  let ab = if a >= b { a } else { b }
  let ba = if b >= a { b } else { a }
  let bc = if b >= c { b } else { c }
  let ab_c = if ab >= c { ab } else { c }
  let a_bc = if a >= bc { a } else { bc }
  let a_top = if a >= 2 { a } else { 2 }
  let bot_a = if 0 >= a { 0 } else { a }
  aa == a && ab == ba && ab_c == a_bc && a_top == 2 && bot_a == a
}

///|
/// `Schedule` intersection (`max`) and union (`min`) delays form a distributive
/// lattice over non-negative nanosecond durations.
pub fn law_schedule_distributive(
  a : Int64,
  b : Int64,
  c : Int64,
) -> Bool where {
  proof_require: a >= 0L && b >= 0L && c >= 0L,
  proof_ensure: res => res == true,
} {
  let max_ab = if a >= b { a } else { b }
  let max_ac = if a >= c { a } else { c }
  let max_bc = if b >= c { b } else { c }
  let min_ab = if a <= b { a } else { b }
  let min_ac = if a <= c { a } else { c }
  let min_bc = if b <= c { b } else { c }
  let lhs1 = if a >= min_bc { a } else { min_bc }
  let rhs1 = if max_ab <= max_ac { max_ab } else { max_ac }
  let lhs2 = if a <= max_bc { a } else { max_bc }
  let rhs2 = if min_ab >= min_ac { min_ab } else { min_ac }
  let abs1 = if a >= min_ab { a } else { min_ab }
  let abs2 = if a <= max_ab { a } else { max_ab }
  lhs1 == rhs1 && lhs2 == rhs2 && abs1 == a && abs2 == a
}

///|
/// `GCRA` Theoretical Arrival Time (`TAT`) is monotone non-decreasing and
/// never falls behind `now`.
pub fn law_gcra_tat_monotone(
  tat : Int64,
  now : Int64,
  emission : Int64,
  granted : Bool,
) -> Bool where {
  proof_require: tat >= 0L &&
  now >= 0L &&
  emission >= 1L &&
  tat <= 1_000_000_000_000L &&
  now <= 1_000_000_000_000L &&
  emission <= 1_000_000_000L,
  proof_ensure: res => res == true,
} {
  let base = if tat > now { tat } else { now }
  let next_tat = if granted { base + emission } else { base }
  next_tat >= tat && next_tat >= now
}

///|
/// Adaptive concurrency window (`Aimd`/`Vegas`/`Gradient`) clamped to `[min, max]`
/// always remains inside `[min, max]`.
pub fn law_window_bounds(
  candidate : Int32,
  min_w : Int32,
  max_w : Int32,
) -> Bool where {
  proof_require: min_w >= 1 && max_w >= min_w && max_w <= 1000000,
  proof_ensure: res => res == true,
} {
  let clamped = if candidate < min_w {
    min_w
  } else if candidate > max_w {
    max_w
  } else {
    candidate
  }
  clamped >= min_w && clamped <= max_w
}
