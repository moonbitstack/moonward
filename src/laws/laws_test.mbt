// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "resilience bound laws" {
  assert_true(@laws.law_bucket_refill_cap(5, 10, 12))
  assert_true(@laws.law_bucket_refill_cap(0, 3, 10))
  assert_true(@laws.law_backoff_bounded(100, 500))
  assert_true(@laws.law_backoff_bounded(300, 500))
}
