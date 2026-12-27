// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "resilience bound and algebra laws" {
  assert_true(@laws.law_bucket_refill_cap(5, 10, 12))
  assert_true(@laws.law_bucket_refill_cap(0, 3, 10))
  assert_true(@laws.law_bucket_refill_i64(5_000_000L, 10_000_000L, 12_000_000L))
  assert_true(@laws.law_backoff_bounded(100, 500))
  assert_true(@laws.law_backoff_bounded(300, 500))
  assert_true(@laws.law_backoff_bounded_i64(100_000L, 500_000L))
  assert_true(@laws.law_error_class_semilattice(0, 1, 2))
  assert_true(@laws.law_schedule_distributive(10L, 20L, 30L))
  assert_true(@laws.law_gcra_tat_monotone(100L, 50L, 10L, true))
  assert_true(@laws.law_gcra_tat_monotone(100L, 200L, 10L, false))
  assert_true(@laws.law_window_bounds(5, 10, 100))
  assert_true(@laws.law_window_bounds(200, 10, 100))
}
