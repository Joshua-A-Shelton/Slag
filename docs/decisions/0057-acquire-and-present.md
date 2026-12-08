# 0057 — Acquire and present

**Status:** Accepted (2026-10-23). Names are placeholders.

```cpp
uint32_t index;
Result r = swapchain->acquire(&index);   // Ok, Suboptimal, OutOfDate, DeviceLost
queue->submit({ .waits = ..., .lists = ..., .signals = ...,
                .acquiredSwapchains = {swapchain} });
r = queue->present(swapchain, PresentMode::Fifo);
```

## Acquire

- D3D12 `GetCurrentBackBufferIndex`; Vulkan `vkAcquireNextImageKHR` with an
  internal binary semaphore.
- Always use the returned index (Vulkan order isn't guaranteed).

## Waiting for the acquired image

- **Explicit:** `SubmitDesc::acquiredSwapchains` lists the swapchains whose
  newly acquired images the submit waits for (ADR 0053 gains this field).
  Vulkan adds the acquire semaphore wait to that submit; D3D12 ignores it.
- Validation reports a submit that uses an acquired image without listing
  its swapchain.

## Present

- `queue->present(swapchain, mode)` on a graphics queue; mode may change
  every present (ADR 0056).
- The swapchain create struct takes the queue it presents on (D3D12 ties a
  swapchain to one queue); presenting elsewhere is a validation error.
- D3D12: `IDXGISwapChain::Present`. Vulkan: an empty internal submit that
  signals the render-done binary semaphore, then `vkQueuePresentKHR`;
  semaphores are recycled with present fences (`swapchain_maintenance1`).
- Returns `Ok`, `Suboptimal`, `OutOfDate`, or `DeviceLost`.
- Vulkan acquire semaphores (fixed 2026-10-24): an image's acquire
  semaphore moves to its present slot at present and is reused only after
  that slot's present fence signals. The present waited for all earlier work
  on its queue, which the work that used the image is ordered before, so the
  submit that waited on the semaphore has finished. Recycling it when its
  image was acquired again, as before, wasn't enough: mailbox and immediate
  modes hand an image back after one frame, so acquiring before waiting for
  frames in flight reused a semaphore with a pending wait (seen on NVIDIA by
  the `render_graph` sample). Acquiring before or after the frame wait now
  both work; the pool grows when every semaphore is still in flight.

## Metal (ADR 0074)

Acquire takes the layer's next drawable and puts its texture behind the
next image in turn; submits listing the swapchain wait for the drawable
(`waitForDrawable:`); present signals it on the swapchain's queue and
presents it. `waitForNextFrame` counts presented handlers.

## User responsibilities

- Barrier the image to `Present` before presenting, and from
  `Undefined`/`Present` before rendering.
- Don't render into an image the GPU still uses (per-frame fences).

## Frame latency (optional capability)

`swapchain->setMaxFrameLatency(n)`, `swapchain->waitForNextFrame(timeout)`.
D3D12: `SetMaximumFrameLatency` + frame latency waitable object. Vulkan:
`VK_KHR_present_id` + `VK_KHR_present_wait`, waiting for frame N − n.
To verify: `present_wait` support on Windows Vulkan drivers.

## Amendment (2026-12-02): the same frame wait on both backends

Found by Crucible (its ADR 0003, review findings): on Windows at 60 Hz,
paced Mailbox ran one frame per refresh on Vulkan but in bursts on D3D12
(frame interval median 0.8 ms, p95 16.2). DXGI's frame latency waitable
signals when a frame leaves the queue, and under Mailbox-style presents
(sync interval 0, flip-discard) a frame leaves as soon as a newer one
replaces it. Decided by the owner: `waitForNextFrame` behaves as Vulkan's
`present_wait` on both, so a consumer never cares which backend it has.

- **D3D12 waits for the display:** after the waitable, until the frame
  statistics (`GetFrameStatistics`) say frame N − n was shown, N the
  presents so far (`GetLastPresentCount` after each) and n the max frame
  latency; looked at again after each vertical blank of the window's
  output (`WaitForVBlank`; the output found again every 120 waits and on
  reconfigure). In every present mode, as on Vulkan: Fifo and Immediate
  frames are mostly shown by then. Without statistics, one vertical blank
  stands in; without an output (WARP), nothing more is waited for; at most
  four vertical blanks, so a window whose frames aren't shown can't hang
  it. The timeout counts across all of it.
- **The default max frame latency is 1 on both** (was 2 on Vulkan, and
  DXGI's own 1 for a waitable swapchain on D3D12, never said): the least
  latency, as Slag's goals favor; a consumer wanting the CPU and GPU to
  overlap sets 2. D3D12 now sets it at creation.
- **Measured** (Crucible's latency harness, RTX 2070 SUPER, 60 Hz, paced,
  max frame latency 1): D3D12 Mailbox's frame interval median 16.67 ms,
  p95 16.75 (Vulkan's 16.65, 18.26); present done 25.4 ms after input
  (Vulkan 23.9); Fifo unchanged (16.67, 16.76); unpaced Mailbox still
  uncapped (2.4 ms). Checked by hand: CI's D3D12 runs on WARP, which has no
  display to wait for.
- `present_wait` on Windows Vulkan drivers: verified on NVIDIA (the runs
  above).

