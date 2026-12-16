<div align="center">

<h1>moonward</h1>

<p><b>Resilience without I/O.</b><br>
A circuit breaker, adaptive load shedding, an adaptive concurrency limit, four limiters, backoff and a deadline.<br>
Every decision is a function of the numbers you pass in, so every sequence is reproducible.</p>

<p>
<a href="https://moonbitstack.github.io/moonward/"><b>site</b></a> &nbsp;·&nbsp;
<a href="https://moonbitstack.github.io/moonward/guide.html"><b>guide</b></a> &nbsp;·&nbsp;
<a href="https://moonbitstack.github.io/moonward/api.html"><b>API</b></a> &nbsp;·&nbsp;
<a href="https://moonbitstack.github.io/moonward/bay.html"><b>the bay</b></a> &nbsp;·&nbsp;
<a href="https://mooncakes.io/docs/moonbitstack/moonward"><b>mooncakes</b></a>
</p>

</div>

---

## What it is

Twelve types that answer one question each: should this call go ahead.

|  | Answers | Refuses when |
|:--|:--|:--|
| **`Breaker`** | Is this backend likely to work? | a draw falls under a refusal fraction built from the last ten seconds of outcomes |
| **`Shedder`** | Should this server take on another call? | the CPU is over its threshold **and** more calls are in flight than the server has shown it can finish |
| **`Limiter`** | How many calls may be in flight, judging by how fast they come back? | in flight has reached a limit that AIMD, Vegas or Gradient moves with every call that finishes |
| **`Bucket`** | Is this call within a rate? | the token is spent; `next` says when the next one lands |
| **`Sliding`** | Is it within a quota over any window-long stretch? | the count reaches the quota |
| **`Period`** | Is it within a quota this period? | the count for the open period is spent |
| **`Gate`** | Is there room right now? | `held` has reached `limit` — it never asks what time it is |
| **`Chained`** | Does the call get past every limiter in a row? | any of them refuses; what the others gave is given back |
| **`Partitioned`** | Is this caller within its own allowance? | the limiter kept for its key refuses |
| **`Backoff`** | When to try again, and how long first? | `more(attempts)` is false, or `ErrorClass` is `Refused` |
| **`Schedule`** | Composable retry/polling lattice (`&`, `\|`, `then`) | `cont` is false (limit, `while_input`, or `max_elapsed` reached) |
| **`ErrorClass`** | Should a failure retry, backpressure, or trip the breaker? | `Refused` never retries (`400`); `Exceeded` backpressures (`429`); `Broken` trips breaker (`503`) |
| **`Deadline`** | How much of the budget is left? | `expired` is true |
| **`Window`** | What does the rolling window hold? | never; it is the array of buckets the others read |

## No clock, no dice

Nothing here reads a clock or draws a random number. `now` is whatever your clock read, in nanoseconds; where a decision is a roll, you pass a draw from `[0, 1)`. That is what makes an hour of traffic a loop over `now`, and a retry sequence testable.

```moonbit
let breaker = @moonward.Breaker::new()
let now = 0L
match breaker.allow(now, 0.42) {
  Some(call) => call.pass(now)   // or call.fail(now)
  None => println("refused")
}
```

## The breaker

There is no open, half-open and closed. The breaker keeps ten seconds of outcomes and refuses each call with a probability that grows with the failures in it, so a struggling backend keeps receiving what it can still serve instead of being cut off and then flooded on recovery.

```text
w     = max( k − (k − floor) · failing / size , floor )
drop  = ( total − protection − w · accepts ) / ( total + 1 )
drop ×= ( size − working ) / size
```

`failing` and `working` are runs at the head of the window, not totals. A success pays for `k` calls — at the preset's 1.5, a backend is left alone until more than a third of its calls fail.

`call` wraps a call in all of that. A refusal raises `Unavailable`, or answers with `fallback`; an error the call raises counts as a failure unless `acceptable` says it is the caller's own, a not found or a bad request:

```moonbit
let breaker = @moonward.Breaker::new()
let clock = () => 0L
let answer = breaker.call(clock, 0.42, () => 7, fallback=_ => 0) catch { _ => -1 }
assert_eq(answer, 7)
```

## The shedder

A call is refused only when the server is both **hot** and **full**:

- **hot** — the CPU is at or over the threshold, or was within the last second and the shedder has refused since;
- **full** — both the moving average and the current count of calls in flight exceed the busiest bucket's passes per millisecond times the fastest bucket's mean response time, scaled down as the CPU nears 100% but never under a tenth.

A CPU spike with nothing queued refuses nothing, and neither does a long queue on an idle CPU. CPU use is read by you, in thousandths, and passed to each `allow`.

## The adaptive limit

`Limiter` is a concurrency limit that finds itself. Each call takes a lease; when the call finishes, its response time is a sample, and the rule moves the limit: up while calls come back as fast as ever, down once they queue.

```moonbit
let limiter = @moonward.Limiter::new(rule=Gradient(@moonward.gradient))
match limiter.acquire(0L) {
  Some(lease) => lease.pass(12_000_000L) // or lease.fail(now) on a timeout, lease.ignore() on a bad request
  None => println("over the limit")
}
assert_eq(limiter.limit(), 20)
```

| Rule | Moves the limit by |
|:--|:--|
| `Aimd` | one up while at least half of it is used, a tenth down on a drop or a call over the timeout |
| `Vegas` | how many calls are queued: the response time over the shortest one seen, which it measures again now and then |
| `Gradient` | how much slower the latest call is than the long-run average, plus a few slots to grow into |
| `MinRtt` | how much slower the latest call is than the fastest since the last probe; every `probe` calls or so it drops to the queue size and measures the fastest again |
| `Fixed` | never |

Vegas is the default. A rule of your own implements `Adapt` and goes in through `Limiter::custom`.

## One allowance, several processes

A bucket is two numbers — the tokens it holds and the moment they were brought up to date — and `step` answers a call against that pair instead of a bucket of your own:

```moonbit
let bucket = @moonward.Bucket::new(10.0, burst=20.0)
let stored = bucket.opening(0L)        // what a key that is not there starts as
let grant = bucket.step(stored, 0L)
if grant.granted {
  // write grant.state back, if the row still holds `stored`
}
assert_eq(grant.state.tokens, 19.0)
assert_eq(grant.wait.nanos, 0L)
```

`grant.state` goes into the store only when the row still holds what was read — a compare-and-set, a transaction, or the script a Redis client runs — and a caller that lost the race reads again and asks again. That is the whole of it: the count is fractional, so the store has to keep it as a number rather than an integer.

A quota per period is shared the same way. Its state is when the open period started and how many events it has counted:

```moonbit
let daily = @moonward.Period::new(1000, @moondate.Span::new(days=1L), align=true)
let counted = daily.step(daily.opening(), 0L)
assert_eq(counted.quota, Under)
assert_eq(counted.state.used, 1)
```

Two processes counting through one store spend one quota between them, and the count starts again for both when the period ends.

## Limiters together

Every limiter here can hand out one permit and take it back, which is the `Permit` trait. `Chained` asks several in a row and gives back what the earlier ones gave when a later one refuses, so a call that does not run spends nothing. `Partitioned` keeps one limiter per key, at most `limit` keys, dropping the one used least recently:

```moonbit
let per_client = @moonward.Partitioned::new(_ => @moonward.Bucket::new(5.0, burst=10.0))
let both = @moonward.Chained::new([
  @moonward.Bucket::new(100.0, burst=100.0),
  @moonward.Gate::new(64),
])
assert_true(per_client.acquire("203.0.113.7", 0L))
assert_true(both.acquire(0L))
```

## Composable schedules

`Schedule[In, Out]` turns backoff, jitter, recursion caps, and elapsed budgets into a pure distributive lattice under `&` (both continue, max delay), `|` (either continues, min delay), and `then`:

```moonbit
let policy = (@moonward.Schedule::recurs(2) &
  @moonward.Schedule::spaced(@moondate.Span::new(millis=50L))).then(
  @moonward.Schedule::recurs(2) &
  @moonward.Schedule::spaced(@moondate.Span::new(millis=200L)),
)
let delays = policy.delays([(), (), (), (), ()])
assert_eq(delays.length(), 4)
```

A limiter of your own implements `Permit` and goes into either.

## A run

`moon run src/examples/limiters` offers one burst of forty calls every two seconds to a bucket, a sliding window and a period, all with a quota of twenty a second. The burst straddles the second boundary:

```text
burst  bucket  sliding  period
    0      21       20      40
    1      21       20      40
    2      21       20      40
    3      21       20      40

five tokens in 200 ms
```

The bucket spends a saved burst and then holds the rate. The slide refuses the twenty-first call in any one-second stretch. The period starts a fresh twenty when the second turns over, so the same burst is counted as twenty on each side and all forty pass.

## Presets

Each policy is a record with a preset of the same name. Copy it and change one field — `{ ..sre, k: 2.0 }` — or build it with `Sre::new(k=2.0)`. There are no per-call overrides.

| Preset | Values |
|:--|:--|
| `sre` | `k` 1.5 decaying to 1.1, protection 5, a probe after 1 s, 40 buckets over 10 s |
| `shed` | 50 buckets over 5 s, CPU threshold 900‰, 1 s assumed response time, average weighted 0.9, 1 s to cool, never under 0.1 of capacity |
| `backoff` | 3 attempts, 100 ms doubling to a 1 s cap, each wait spread by a fifth either way |
| `aimd` | start at 20 within 20 and 200, keep 0.9 on a drop, a call over 5 s is a drop |
| `vegas` | start at 20, at most 1000, no smoothing, alpha 3, beta 6, threshold and step 1, probe 30 |
| `gradient` | start at 20 within 20 and 200, smoothing 0.2, 4 slots on top, a 600-call average, tolerance 1.5 |

Durations are `@moondate.Span`, so the package brings `moondate` with it.

## Examples

| Program | What it shows |
|:--|:--|
| [`src/examples/minimal`](src/examples/minimal/main.mbt) | one breaker, one failing backend, four lines of output — the smallest thing that works |
| [`src/examples/limiters`](src/examples/limiters/main.mbt) | the same bursty traffic through all three quotas |
| [`src/examples/tour`](src/examples/tour/main.mbt) | a breaker under an outage, a shedder under rising load, one step through each limiter |
| [`src/examples/guide`](src/examples/guide/main.mbt) | the guide as one program, in the order you read it |

The [bay](https://moonbitstack.github.io/moonward/bay.html) runs the same code compiled to JavaScript, with the knobs on the outside.

## Conformance

Every policy decision is verified by differential replay against Netflix `concurrency-limits` reference vectors (`scripts/gen_vectors/min_rtt/MinRttVectors.java`) and automated single-mutation fault injection (`scripts/check_mutations.py`) in the parallel `conformance` CI job.

## Licence

Apache-2.0. See [LICENSE](LICENSE).
