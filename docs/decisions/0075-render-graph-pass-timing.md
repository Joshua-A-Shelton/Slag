# 0075 — Timing render graph passes

**Status:** Accepted (2026-12-17), asked for by Crucible's profiler. Names
are final (docs/naming.md), the owner's choice.

## Context

An engine profiling its frames wants each pass's GPU time. Only the graph
knows where its passes start and end in their command buffers, which queue
they're on, and when the frame that used a slot has finished; doing it
outside would mean timing whole submits, or wrapping every pass's record
function.

## Decision

- **`RenderGraphDesc::timePasses`** turns it on. Each graphics and compute
  pass writes a timestamp at the start of its command buffer and one at
  the end, so its time includes the barriers the graph records around it.
- **`RenderGraph::passTimings()`**, from `beginFrame` on, returns the timed
  passes of the frame that last used the frame slot (the one `beginFrame`
  just waited for), in declaration order: `PassTiming` { `name` (the
  graph's copy), `queue`, `beginNs`, `endNs` }. It's empty until
  `framesInFlight` frames have run.
- **Times are on the CPU's clock**, converted with
  `CommandQueue::calibrateTimestamps` (ADR 0051), so they line up with the
  engine's own CPU timings (`std::chrono::steady_clock` on MSVC and
  libstdc++). The graph calibrates once per queue, then every 64 frames,
  as the clocks drift apart slowly. Timestamps with fewer than 64 valid
  bits wrap; the difference from the calibration is taken in those bits.
- **Needs `timestampCalibration`.** A device without it gets a message
  and no timing, rather than times that can't be placed. D3D12 and Metal
  always have it; Vulkan through `VK_KHR_calibrated_timestamps`, which
  every driver in CLAUDE.md §3 supports.
- **Copy-queue passes aren't timed:** copy-queue timestamps are an
  optional capability (ADR 0051), and none of NVIDIA's.

## How it works

- Per frame slot and queue (graphics, compute), a timestamp pool and a
  readback buffer, grown to the next power of two (at least 64 queries)
  when a frame has more passes. `beginFrame` has waited for the slot's
  previous frame, so its pool can be replaced.
- **No extra submit.** In `compile`, each queue's last pass in submit order
  is given the resolve of its queue's pool, after its own end timestamp:
  the queue's earlier passes were submitted before it. On Vulkan the
  resolve also resets the queries (ADR 0051), so the next frame in the slot
  can write them.
- `beginFrame` reads the results, as Slag's own query tests do after the
  semaphore wait, and copies the names, so they last until the next
  `beginFrame`.
- Metal: each pool is a counter heap, of which a process may have 32 (ADR
  0074); a graph uses at most two per frame in flight.

## Consequences

- A timed pass costs two timestamps, and each queue's last pass a resolve.
  An untimed graph is unchanged.
- Tests: `render graph - passes timed on the GPU` on every backend:
  compute, graphics, and copy passes over four frames with two in flight;
  the names, queues, and order, and that the times fall between the
  frame's submit and the wait for it.
