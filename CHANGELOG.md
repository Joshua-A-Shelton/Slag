# Changelog

Slag follows semantic versioning (ADR 0070). There is no stable ABI.

Versions restarted at 0.x on 2027-01-01, as the API is still changing.
0.1.0 to 0.2.2 were first tagged 1.0.0 to 1.1.2 (ADR 0070).

## 0.3.1 — 2027-01-02

### Changed

- The message for a lost device says why, on D3D12 and Metal (ADR 0054).

### Fixed

- Metal: waits end with `DeviceLost` when the device is lost, instead of
  hanging.
- D3D12: `waitForNextFrame` ends when the device is lost.
- After a loss, `Semaphore::value()` returns `UINT64_MAX` on every backend,
  and `signal()` no longer reports a validation error.

## 0.3.0 — 2027-01-01

### Added

- `SwapchainDesc::minImageCount` takes 2 to 16 instead of 2 or 3. More images
  let Mailbox draw more frames per refresh on D3D12. Metal still has at most 3
  (ADR 0056).

- Transparent swapchains: `SwapchainDesc::transparent` lets what's behind
  the window show through by the images' alpha, and
  `GraphicsDevice::supportsTransparentSwapchain()` says whether a window
  can have one. Vulkan and Metal; not yet on D3D12 (ADR 0076).

- Render graph pass timing: `RenderGraphDesc::timePasses` times each
  graphics and compute pass on the GPU, and `RenderGraph::passTimings()`
  returns a finished frame's passes on the CPU's clock (ADR 0075).

- `tools/make-windows-arm64-tests.ps1` packs the tests and samples to run on
  a Windows ARM64 PC, using the new CMake option `SLAG_PORTABLE_TESTS`
  (ADR 0070).
- `tools/run-mac-tests.sh`: builds and runs every test on a Mac and zips
  the results to send back (ADR 0074).
- Metal ignores pipeline cache data and saves an empty blob, relying on
  the system shader cache (ADRs 0043, 0074).
- Metal depth bounds test on Apple10 GPUs, and a backend test that the
  test compares the stored depth on every backend (ADRs 0040, 0074).
- Metal defragmentation: moved resources keep their pointers and contents
  (ADRs 0062, 0074).
- `slag/native/Metal.h`: `slag::metal::native(object)` for every Metal
  object but the instance, Objective-C++ only (ADRs 0071, 0074).
- Metal swapchains on a `CAMetalLayer`: Fifo and Immediate, HDR, frame
  latency. Samples run on Metal with `--backend metal` (ADRs 0056, 0057,
  0059, 0074).
- Metal timestamp and occlusion queries and clock calibration. Metal
  devices hold 32,768 occlusion queries in all, and a process at most 32
  timestamp pools (ADRs 0051, 0074).
- Backend tests are registered for Metal where the backend supports them,
  and a new test clears ranges of 3D slices and array layers on every
  backend (ADR 0074).
- Metal 4 backend (ADR 0074):
  `Backend::Metal`, `ShaderFormat::Metallib`, `WindowKind::MetalLayer`,
  `MetalOptions`, and `SLAG_BACKEND_METAL`.
- `shaders/slag.slang` (`import slag;`), the slot accessors
  `heapResource<T>`, `heapSampler<T>` and `nonUniform`: one shader source
  for D3D12, Vulkan and Metal (ADRs 0073, 0074). `slag_add_shader` builds
  metallibs when the Metal backend is on and puts the module on the import
  path, which `SLAG_SHADER_MODULE_DIR` names for other shader builds. The
  test and sample shaders use the accessors; test compute entry points are
  `computeMain`, since Metal reserves `main`.
- `GraphicsDeviceCapabilities::sampleMask`: a pipeline sample mask other
  than all ones needs it; Metal has none (ADR 0074).
- `GraphicsDeviceCapabilities::samplerLodBias`: a nonzero
  `SamplerDescriptor::mipLodBias` needs it; Metal has it on Apple10 GPUs
  only (ADR 0074).
- `GraphicsDeviceCapabilities::multiDrawIndirect`: indirect draws with a
  count above 1 and the `...IndirectCount` draws need it; Metal has neither
  (ADRs 0047, 0074).
- `.slagmetal` shader files for Metal: a metallib behind a header with each
  compute entry point's thread group size, which Metal needs at dispatch
  (ADR 0074).

- `slag_add_shader` fails the build when Metal lays out a shader's push
  constants or root constant buffer differently from D3D12 and Vulkan;
  `ALLOW_LAYOUT_DIFFERENCES` skips the check. ADR 0034 has the rule for
  structs that read the same everywhere.

### Changed

- `ShaderStage::entryPoint` has no default and must be set; it was
  `"main"`, a name Metal reserves (ADRs 0036, 0074).
- `limits::maxVertexBufferSlots` is 28 (was 32) and
  `limits::maxVertexAttributes` 31 (was 32), within Metal's limits
  (ADR 0074).
- `CommandBuffer::copyTexture` takes whole texels: both locations' plane is
  `Color`, and depth/stencil textures copy both planes; Metal has no
  one-plane texture copy (ADRs 0048, 0074). Buffer copies still take one
  plane.
- A command buffer that resumes a render pass can't suspend a later one,
  on every backend; Metal doesn't allow it (ADRs 0046, 0074).
- After a command buffer's resumed render pass, it can't do copy or compute
  work, or record barriers, on every backend; Metal faults. Put them in a
  later command buffer, which may be in the same submit (ADRs 0046, 0074).
- 1D textures and 1D arrays have one mip and can't be render targets,
  on every backend; Metal has neither (ADRs 0021, 0074).
- `WindowKind` values from 0x80 up are reserved for external backends, as
  `Backend` and `ShaderFormat` values are (ADR 0055).

### Fixed

- Metal: barriers hold for work after a render pass and in later command
  buffers of the same submit; they were dropped (ADR 0074).
- Metal: timestamps outside render passes are right while other programs
  use the GPU. Each now costs a compute encoder, and later work waits for
  it (ADR 0074).
- Metal: `CommandQueue::calibrateTimestamps` still matches
  `std::chrono::steady_clock` after the Mac has slept (ADRs 0051, 0074).
- Metal: a transparent swapchain with `R10G10B10A2Unorm` fails with
  `Unsupported` instead of turning opaque, as macOS ignores its alpha
  (ADR 0076).
- Metal: a lost device is reported after any submit, not only a queue's
  first (ADR 0074).
- D3D12: a texture in `DepthStencilRead` can be a depth attachment and be
  read by shaders at once, as documented. The debug layer rejected the
  barrier (ADR 0049).
- `slag_add_shader` passes `-fvk-use-dx-layout` for Vulkan, as ADR 0034
  requires: Vulkan shaders it built used std140/std430 offsets, unlike
  D3D12. CLAUDE.md's list of required flags now includes it.
- `slag_add_shader` runs spirv-val with `--scalar-block-layout`, which
  `-fvk-use-dx-layout` needs.

## 0.2.2 — 2026-12-02

### Changed

- `Swapchain::waitForNextFrame` on D3D12 waits until frame N − n has been
  shown, as Vulkan's `present_wait` does, in every present mode: under
  Mailbox, D3D12 no longer lets frames through in bursts (ADR 0057's
  amendment).
- The default max frame latency is 1 on both backends (was 2 on Vulkan):
  the least latency by default. Set 2 for the CPU and GPU to overlap.

## 0.2.1 — 2026-11-02

### Changed

- Vulkan devices enable `shaderDemoteToHelperInvocation` (required by
  Vulkan 1.3) and the baseline checks it, so `discard` works as in D3D12:
  Slang compiles it to SPIR-V's demote-to-helper (ADRs 0012, 0034).

## 0.2.0 — 2026-10-29

### Changed

- The render graph's handles are renamed `RenderGraphTexture` and
  `RenderGraphBuffer`, so engines can name their own handles freely.
  `TextureHandle` and `BufferHandle` remain as `[[deprecated]]` aliases
  until 1.0 (ADR 0070, 0072).

## 0.1.2 — 2026-10-28

### Changed

- Vulkan devices enable `scalarBlockLayout` (core 1.2, mandatory in 1.4)
  and the baseline checks it, so SPIR-V compiled with
  `-fvk-use-dx-layout` can use D3D12's packed structured-buffer layout
  (ADRs 0012, 0034).

## 0.1.1 — 2026-10-26

### Fixed

- Vulkan swapchains raise `minImageCount` to the surface's minimum for each
  present mode they can switch to, not only the minimum reported without a
  mode. RADV on Wayland needs 4 images for Mailbox; asking for 3 was a
  validation error (VUID-VkSwapchainCreateInfoKHR-presentMode-02839).

## 0.1.0 — 2026-10-24

The first release: a thin C++20 abstraction over Direct3D 12 (Agility SDK
1.619.6, Shader Model 6.8, Enhanced Barriers) and Vulkan 1.4 with
`VK_EXT_descriptor_heap`, on Windows and Linux.

### Core

- Instances choose a backend at creation and list the devices that meet the
  baseline; devices are initialized with a chosen number of graphics,
  compute, and copy queues (ADRs 0008, 0012, 0054).
- One function table per backend, called directly when one backend is
  compiled in; no virtual dispatch (ADRs 0001, 0065).
- `Result<T>` and `Status` everywhere, `[[nodiscard]]`; no exceptions, no
  RTTI (ADR 0060).
- The debug callback receives a `DebugMessage` struct, so fields can be
  added later (ADR 0011).
- CPU allocations through `AllocatorCallbacks` (ADR 0066).
- Capabilities for optional features, never silent emulation (ADR 0015).

### Resources and memory

- Buffers and textures (1D, 2D, 3D, cube, arrays, MSAA; textures report
  what they were created with), with automatic placement in Slag's TLSF sub-allocator, placement in user memory blocks,
  aliasing, and dedicated allocations for large resources (ADRs 0006, 0023,
  0061).
- Memory kinds GpuOnly, Upload, Readback, and GpuUpload; memory budgets
  (ADR 0019).
- Formats with a guaranteed support table and per-device queries (ADR 0022,
  `docs/format-support.md`).
- Defragmentation passes for movable resources, with stable pointers:
  `recordCopies` takes each moved texture's layout and records the barriers
  (ADR 0062).

### Descriptors and pipelines

- Bindless only: one resource heap and one sampler heap per device, written
  per descriptor kind at an index (ADRs 0029, 0031).
- A fixed pipeline layout: 128 bytes of push constants and a root constant
  buffer at `register(b1)` (ADRs 0003, 0044).
- Graphics and compute pipelines from DXIL and SPIR-V, compiled with Slang
  (ADR 0034); a pipeline cache blob (ADR 0043).

### Commands and synchronization

- Dynamic rendering, including render passes split across command buffers
  (ADR 0046); draws, indexed and indirect draws with GPU counts, dispatches
  (ADR 0047).
- Copies between buffers and textures, and MSAA resolves (ADR 0048).
- Enhanced-Barriers-style barriers on both backends (ADR 0049). A submit
  starts after earlier work on its queue has finished and is visible, as at
  D3D12's `ExecuteCommandLists` boundaries.
- Timeline semaphores for CPU and queue waits: `semaphore->wait()`, and
  `slag::waitSemaphores()` for all or any of several.
- Timestamp and occlusion queries, and CPU/GPU clock calibration
  (ADR 0051).
- Debug labels (ADR 0050).

### Presentation

- Swapchains on Win32, Xlib, XCB, and Wayland windows, with switchable present
  modes, resizing (`resize` keeps every other setting), HDR color spaces and metadata, tearing, and frame latency
  control (ADRs 0055–0059).

### Debugging

- Slag validation of every call in validation builds, with a stale-pointer
  quarantine and descriptor-slot tracking (D3D12 poison descriptors); all
  412 checks are tested without a GPU (ADRs 0016, 0031, 0052, 0067).
- Debug names on every object, in every build (ADR 0017).
- Crash diagnostics: D3D12 DRED and Vulkan `VK_EXT_device_fault` reports on
  device loss (ADR 0014).
- Native interop: every object's native handles, and native commands
  recorded mid-stream (ADR 0071).

### Render graph (optional module)

- `slag::rendergraph`: passes declare resource uses; the graph records
  barriers, splits submits with semaphores between queues, begins and ends
  rendering, places transient resources in shared memory, lets passes
  record on several threads, tracks textures per mip and layer, creates
  transient 2D, array, cube, cube-array, and 3D textures, and runs
  defragmentation passes after a frame (ADR 0072).

### Utilities and samples

- `util/DescriptorAllocator.h` and `util/DeferredDestroyer.h` (ADRs 0032,
  0069).
- Samples: triangle, textured_quad, compute, bindless, multi_queue,
  render_graph, crash.

### Not in 1.0

Native object import, mesh shaders, ray tracing, sparse resources, external
memory and OpenXR, transparent windows, render-pass resolves (cut, ADR
0049), and the Vulkan 1.3 fallback. The planned work after 1.0 is listed in
`docs/milestones.md` ("After v1.0").

### Tested on

RADV (RX 7900 XT, Raphael iGPU) on Linux; NVIDIA RTX 2070 SUPER (driver
621.01) on Windows 11 with D3D12 and Vulkan; WARP in hosted CI.
