name = "moonbitstack/moonward"

version = "0.5.0"

readme = "README.md"

repository = "https://github.com/moonbitstack/moonward"

license = "Apache-2.0"

keywords = [
  "resilience",
  "fault-tolerance",
  "circuit-breaker",
  "rate-limit",
  "rate-limiter",
  "token-bucket",
  "gcra",
  "codel",
  "sliding-window",
  "load-shedding",
  "adaptive-concurrency",
  "vegas",
  "aimd",
  "backoff",
  "retry",
  "hedging",
  "bulkhead",
  "deadline",
  "timeout",
  "throttling",
  "sans-io",
  "polly",
  "resilience4j",
  "tower",
  "governor",
  "concurrency-limits",
  "go-zero",
]

description = "Resilience for MoonBit without I/O: circuit breaking, load shedding, rate limits and deadlines."

source = "src"

import {
  "moonbitstack/moondate@0.5.0",
  "moonbitstack/moonknob@0.5.0",
  "moonbitlang/async@0.22.11",
}
