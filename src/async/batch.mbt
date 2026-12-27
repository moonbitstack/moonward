// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Micro-batching request coalescer.
///
/// Collects concurrent single-item `submit` calls within `linger` or until
/// `max_batch` items arrive, invokes `dispatch` once with the whole slice, and
/// delivers each item's response in exact positional order.
pub struct BatchGather[Req, Res] {
  max_batch : Int32
  linger : @moondate.Span
  dispatch : async (Array[Req]) -> Array[Res]
  pending : Array[(Req, @masync.Semaphore, Ref[Result[Res, Error]?])]
  mut flushing : Bool
}

///|
/// Construct a [`BatchGather`] coalescer.
///
/// # Parameters
/// - `max_batch` : maximum items per batch call (clamped to `>= 1`)
/// - `linger` : wait window for additional concurrent items before flushing
/// - `dispatch` : backend batch handler returning one `Res` per input `Req`
pub fn[Req, Res] BatchGather::new(
  dispatch : async (Array[Req]) -> Array[Res],
  max_batch~ : Int32 = 32,
  linger~ : @moondate.Span = @moondate.Span::new(millis=5L),
) -> BatchGather[Req, Res] {
  {
    max_batch: if max_batch < 1 {
      1
    } else {
      max_batch
    },
    linger,
    dispatch,
    pending: [],
    flushing: false,
  }
}

///|
/// Number of requests currently buffered waiting for the next batch flush.
pub fn[Req, Res] BatchGather::pending_count(
  self : BatchGather[Req, Res],
) -> Int32 {
  self.pending.length()
}

///|
async fn[Req, Res] BatchGather::flush_once(
  self : BatchGather[Req, Res],
) -> Unit {
  if self.pending.length() == 0 {
    return
  }
  let take = if self.pending.length() > self.max_batch {
    self.max_batch
  } else {
    self.pending.length()
  }
  let batch : Array[(Req, @masync.Semaphore, Ref[Result[Res, Error]?])] = []
  let reqs : Array[Req] = []
  for _i = 0; _i < take; _i = _i + 1 {
    let slot = self.pending.remove(0)
    batch.push(slot)
    reqs.push(slot.0)
  }
  let outcome : Result[Array[Res], Error] = Ok((self.dispatch)(reqs)) catch {
    e => Err(e)
  }
  match outcome {
    Ok(responses) =>
      for i = 0; i < batch.length(); i = i + 1 {
        let slot = batch[i]
        if i < responses.length() {
          slot.2.val = Some(Ok(responses[i]))
        } else {
          slot.2.val = Some(Err(@moonward.Unavailable))
        }
        slot.1.release()
      }
    Err(e) =>
      for slot in batch {
        slot.2.val = Some(Err(e))
        slot.1.release()
      }
  }
}

///|
/// Submit one request into the current micro-batch and await its paired result.
pub async fn[Req, Res] BatchGather::submit(
  self : BatchGather[Req, Res],
  req : Req,
) -> Res {
  let sem = @masync.Semaphore(1, initial_value=0)
  let result : Ref[Result[Res, Error]?] = Ref(None)
  let slot = (req, sem, result)
  self.pending.push(slot)
  if self.pending.length() >= self.max_batch {
    self.flush_once()
  } else if !self.flushing {
    self.flushing = true
    let ms = (self.linger.nanos / 1_000_000L).to_int()
    if ms > 0 {
      @masync.sleep(ms)
    }
    self.flushing = false
    self.flush_once()
  } else {
    sem.acquire()
  }
  match result.val {
    Some(Ok(v)) => v
    Some(Err(e)) => raise e
    None => {
      sem.acquire()
      match result.val {
        Some(Ok(v)) => v
        Some(Err(e)) => raise e
        None => raise @moonward.Unavailable
      }
    }
  }
}
