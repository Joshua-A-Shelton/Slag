# 0054 — Queue counts and device loss

**Status:** Accepted (2026-10-23). Supersedes the "one queue of each type"
part of ADR 0009. Names are placeholders.

## Queue counts

- Device initialization takes a **queue count per type** (graphics,
  compute, copy), default 1 each.
- D3D12: creates the requested queues.
- Vulkan: separate hardware queues where available; beyond that, queues
  share hardware as in ADR 0009 (internal lock; deadlock rule).
- Queue priorities stay cut.

## Device loss

- `submit`, `waitFences`, `waitIdle`, and present return `DeviceLost`.
  `device->status()` can be queried at any time.
- The first detection triggers the crash report (ADR 0014).
- After loss, every call except destroy does nothing and returns
  `DeviceLost` (or an empty result).
- Recovery is the user's job: destroy everything on the device, then
  initialize a graphics device again.

| Detection | D3D12 | Vulkan |
|---|---|---|
| Reason / status | `GetDeviceRemovedReason` | `VK_ERROR_DEVICE_LOST` |
| Fences | values become `UINT64_MAX` | `VK_ERROR_DEVICE_LOST` from waits/queries |
| Present | `DXGI_ERROR_DEVICE_REMOVED` / `_RESET` | `VK_ERROR_DEVICE_LOST` |

## Amendment (2027-01-02): causes and waits

- The message for the loss says why, with or without `crashDiagnostics`:
  - **D3D12:** what `GetDeviceRemovedReason` means, and its code. Any
    reason counts as lost; before, one that Slag didn't know, such as
    `DXGI_ERROR_INVALID_CALL`, came back as `Unsupported`.
  - **Metal:** the commit error's text, domain and code.
  - **Vulkan:** `VK_ERROR_DEVICE_LOST` has no cause, and
    `VK_EXT_device_fault` has to be enabled with the device. So the message
    says to turn `crashDiagnostics` on, where the device has the extension.
- The cause isn't returned as a value: nothing needs it yet.
- A loss ends every wait with `DeviceLost`:
  - **D3D12:** fences do this by themselves. `waitForNextFrame` waits for
    the swapchain's own event, so it also watches an event that a fence sets
    at `UINT64_MAX`.
  - **Vulkan:** its waits return `VK_ERROR_DEVICE_LOST`.
  - **Metal:** nothing promises that they complete, so Slag keeps a list of the blocked waits
    and wakes them (ADR 0074).
- `Semaphore::value()` is `UINT64_MAX` after a loss on every backend.
- A wait doesn't give up by itself. If the driver never reports an error, a
  wait without a timeout never ends: Slag can't tell a stuck GPU from a long
  job.
- Tests: D3D12 removes its device with `ID3D12Device5::RemoveDevice`; on
  Vulkan and Metal Slag is told that the device is lost. No test causes a
  real GPU fault, so what Metal reports after one is unchecked.
