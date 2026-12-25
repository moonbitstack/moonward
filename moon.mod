name = "moonbitstack/moonward"

version = "0.4.1"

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
  "sliding-window",
  "load-shedding",
  "backoff",
  "retry",
  "deadline",
  "timeout",
  "throttling",
  "polly",
  "resilience4j",
  "tower",
]

description = "Resilience for MoonBit without I/O: circuit breaking, load shedding, rate limits and deadlines."

source = "src"

import {
  "moonbitstack/moondate@0.3.0",
  "moonbitstack/moonknob@0.4.0",
  "moonbitlang/async@0.22.11",
}
