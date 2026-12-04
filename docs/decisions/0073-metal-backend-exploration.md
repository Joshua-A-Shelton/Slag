# 0073 — Metal backend (exploration)

**Status:** Exploratory (2026-12-03). No decision: macOS stays out of scope
(CLAUDE.md §3, ADR 0070). Recorded so the findings are at hand if Metal is
revisited.

## Shader contract

Slag's contract: shaders index `ResourceDescriptorHeap[i]` /
`SamplerDescriptorHeap[i]` with slot indices from push constants, read the
root constant buffer at `register(b1)`, and get 128 bytes of push constants
(ADRs 0003, 0034, 0044).

- **Slang's Metal target (2026.18.2) can't keep it.** `tests/shaders`
  FillBuffer, RootConstants, and DescriptorKinds fail: "uses features that
  are not available … for 'metal' compilation target", at
  `ResourceDescriptorHeap[...]`. Slang's `DescriptorHandle<T>` compiles for
  both targets, but means a heap index on D3D12 (`uint2`, `.x` indexes
  `ResourceDescriptorHeap`) and the resource itself on Metal (`uint device*`
  in the push data): Metal shaders would want pointers or resource IDs
  where Slag hands out slot indices. `register(b1)` survives
  (`[[buffer(1)]]`, push constants at `[[buffer(2)]]`).
- **Apple's Metal Shader Converter (DXIL → metallib) can.** It lists SM 6.6
  "Dynamic resources"; WWDC23 session 10124 describes a top-level argument
  buffer laid out to "match your root signature", into which you "may also
  embed raw buffers and 32-bit constants". Slag's Metal backend would keep
  the resource and sampler heaps as GPU buffers of the converter's
  descriptor entries (written by the `write*` functions) and put the push
  constants and the root constant buffer's address in the top-level argument
  buffer. Shaders stay one Slang source: Slang → DXIL → converter → metallib,
  a third `ShaderFormat`.
- **Unverified:** the entry layout and bind points (from memory, three
  64-bit words: address, texture ID, metadata); the manual ships only in the
  download. The converter runs on macOS 13+ or Windows 10+ (not Linux); its
  output needs Argument Buffers Tier 2 and macOS 14+. It is closed source: a
  new tool dependency (ADR 0061), and the runtime header's license needs
  checking.

## Mapping within the 1.0 API

- **Encoders:** Metal 4 merges blit into `MTL4ComputeCommandEncoder`. A Slag
  command buffer needs a render encoder per `beginRendering` and a compute
  encoder opened lazily for dispatches and copies outside passes.
- **Barriers:** Metal 4 treats all resources as untracked and has
  `barrierAfterEncoderStages:beforeEncoderStages:`,
  `barrierAfterQueueStages:beforeStages:`, and
  `barrierAfterStages:beforeQueueStages:` (with visibility options): close
  to Slag's sync before/after. Layouts become no-ops. A barrier between
  passes is held for the next encoder; the submit boundary (ADR 0049) is a
  queue barrier at the start of each submit, as on Vulkan.
- **Push constants:** no inline data in Metal 4; a per-command-buffer ring
  buffer, kept across `reset()`.
- **Split render passes: native.** `MTL4RenderEncoderOptions` suspending /
  resuming; the command buffers are committed together in one call,
  intermediate ones both resume and suspend, and nothing else is encoded in
  between, matching Slag's rule (ADR 0046) and Vulkan's. Metal adds: a
  command buffer that resumes a pass can't then start suspending another.
  Slag would have to forbid that everywhere (a tightening).
- **Indirect: the gap.** Metal's draw calls take indirect arguments for one
  draw only; nothing performs many draws or reads a GPU-written count.
  - `drawIndirect(…, drawCount)`: a loop of single indirect draws. Correct,
    but one Slag call becomes `drawCount` native calls (not thin).
  - `drawIndirectCount` and GPU-driven counts: indirect command buffers. A
    compute kernel encodes draws (`render_command::draw_primitives`) and the
    pass executes a GPU-written range (`executeCommandsInBuffer` with an
    `MTLIndirectCommandBufferExecutionRange`). The kernel must run before the
    render pass, but Slag only learns of the draw inside it, so a
    transparent version would end the pass, run the kernel, and restart it
    with load ops: discarding tile memory on Apple GPUs and silently changing
    the pass. That is emulation, which §5 rules out.

## Metal as a first-class backend (a 2.0)

- Scope: macOS (Apple silicon; Metal 4 APIs from macOS 26), CLAUDE.md §3
  and ADR 0070. Hosted CI can't test Metal 4 (see "Hosted runners").
- Shaders: a metallib `ShaderFormat` via the converter; heap indices
  unchanged.
- Indirect: multi-draw and draw-count indirect become capabilities (false on
  Metal), plus a portable GPU-driven object prepared outside a render pass
  and executed inside one: D3D12 `ExecuteIndirect`, Vulkan
  `VK_EXT_device_generated_commands`, Metal indirect command buffers.
- Split passes: Metal's tighter rule on every backend.
- Windows: a `CAMetalLayer` window kind. Mailbox and frame latency are
  already queried; HDR maps to the layer's extended-range settings; unified
  memory and `GpuUpload` were designed in. The render graph is unaffected.
- §5's rule stays: anything a backend lacks is a capability, never
  emulation.

## Hosted runners (probed 2026-12-04)

A temporary workflow on GitHub's arm64 `macos-15` (15.8.2) and `macos-26`
(26.7.2) runners; `macos-14` didn't run. Both report the same device,
"Apple Paravirtual device":

- Runs real work: a compute dispatch reading its input through a GPU
  address stored in an argument buffer gave the right results.
- Argument Buffers Tier 2, unified memory, `MTLGPUFamilyMac2`; **not**
  `Apple7`+ or `Metal3`; no ray tracing. 3.5 GB max buffer.
- **No Metal 4:** on macOS 26 the MTL4 entry points exist, but
  `makeMTL4CommandQueue()` returns nil.

So hosted CI can test only a backend written on the pre-Metal 4 API,
which changes the mapping above: no suspending/resuming passes across
command buffers (a parallel render encoder covers threads within one
command buffer only), and residency and hazards are handled the older way.
A Metal 4 backend needs real Apple silicon (a Mac, or a rented one).
Whether Metal Shader Converter output runs on a device without `Metal3`
is unchecked.

## Sources

Local `slangc` 2026.18.2 runs (`-target metal`, `-target hlsl`); Apple's
Metal Shader Converter page and WWDC23 session 10124; Apple documentation
(JSON) for `MTL4RenderEncoderOptions`, `MTL4CommandEncoder`,
`MTL4ComputeCommandEncoder`, `MTLRenderCommandEncoder`,
`MTLIndirectCommandBufferExecutionRange`, and "Encoding indirect command
buffers on the GPU".
