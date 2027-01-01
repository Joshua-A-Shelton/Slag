# 0073 — Metal backend (exploration)

**Status:** Exploratory (2026-12-03). The findings below are the basis of
ADR 0074 (2026-12-07), which brings a Metal 4 backend into scope for 0.3.0.

## Shader contract

Slag's contract: shaders index `ResourceDescriptorHeap[i]` /
`SamplerDescriptorHeap[i]` with slot indices from push constants, read the
root constant buffer at `register(b1)`, and get 128 bytes of push constants
(ADRs 0003, 0034, 0044).

- **Slang's Metal target can't compile the contract as written.** At
  `ResourceDescriptorHeap[...]` it fails ("uses features that are not
  available … for 'metal' compilation target"), and building a handle from
  heap bits (`Texture2D.Handle(uint2)`) is also rejected.
- **Slang's Metal target keeps the slot contract through accessors
  (preferred, verified 2026-12-07).** Shaders call small functions instead
  of indexing the heaps; `__target_switch` makes them
  `ResourceDescriptorHeap[slot]` on D3D12 and Vulkan (output unchanged) and
  an index into a table of handles on Metal:

  ```slang
  struct TextureEntry { Texture2D<float4>.Handle handle; };
  StructuredBuffer<TextureEntry> metalTextures : register(t0);
  Texture2D<float4> slotTexture2D(uint slot)
  {
      __target_switch
      {
      case metal: return *metalTextures[slot].handle;
      default: return ResourceDescriptorHeap[slot];
      }
  }
  ```

  Every Metal entry is 8 bytes: a texture's or sampler's `gpuResourceID`, a
  buffer's GPU address. A Metal backend would keep each heap as one buffer
  of these entries (written by the `write*` functions) and bind the
  resource heap as every resource table, the sampler heap as the sampler
  table. The C++ API and slot indices are unchanged. Findings:
  - Metal accepts device pointers only to structs: `StructuredBuffer<T.Handle>`
    becomes `texture2d device*` or `uint device* device*`, which Metal rejects
    as a kernel argument or a struct field. Wrapping each handle in a
    one-field struct (`TextureEntry`) works. A known Slang bug: issue
    shader-slang/slang#11970 ("Variant 3"; reproduced, open as of
    2026-12-07); the planned fix wraps the elements in the compiler, after
    which the accessors can drop the entry structs.
  - Related Slang work, none in a release yet (latest 2026.23.1):
    shader-slang/slang#10842 (Metal `DescriptorHandle` support), blocked on
    shader-slang/slang#13900 (top-level handles bound as resources rather
    than data); shader-slang/slang#13755 (open pull request: rebuild texture
    and sampler handles from their bits, which would allow one untyped heap
    of 8-byte entries indexed from bits).
  - `register(tN)` / `register(bN)` pin Metal `[[buffer(N)]]` indices (one
    index space): the tables must not collide with the push constants and
    `b1`. Unused tables vanish from HLSL and SPIR-V output.
  - Verified on the hosted `macos-15` runner (Apple Paravirtual device,
    no `Metal3` family): one compute shader sampling a texture through a
    sampler, reading a `ByteAddressBuffer`, and writing a
    `RWByteAddressBuffer`, all from slots, gave correct results. SPIR-V
    passes `spirv-val`.
  - Costs: shaders that target Metal must use the accessors. A Metal
    buffer entry is a bare pointer, so its size is lost (no
    `GetDimensions`, no bounds); formatted buffers need texture buffers.
- **The accessor module (drafted 2026-12-07; built as `shaders/slag.slang`,
  ADR 0074).**
  `slag.slang` (`import slag;`), with one generic pair covering every
  resource kind:

  ```slang
  struct SlagHeapEntry<T : IOpaqueDescriptor> { DescriptorHandle<T> handle; };
  struct SlagMetalHeaps { uint64_t resources; uint64_t samplers; };
  ConstantBuffer<SlagMetalHeaps> slagMetalHeaps : register(b2);

  T heapResource<T : IOpaqueDescriptor>(uint slot)
  {
      __target_switch
      {
      case metal: return *((SlagHeapEntry<T>*)slagMetalHeaps.resources)[slot].handle;
      default: return *DescriptorHandle<T>(uint2(slot, 0));
      }
  }
  // heapSampler<T>(slot): the same over slagMetalHeaps.samplers.
  ```

  - `slangc` checks only: HLSL output is exactly today's
    `T(ResourceDescriptorHeap[slot])` / `SamplerDescriptorHeap[slot]`;
    SPIR-V passes `spirv-val`; Metal casts the heap address to a pointer to
    entry structs (one heap address for every resource kind, instead of a
    table per kind).
  - Verified 2026-12-07 on hosted `macos-15` and `macos-26` runners (Apple
    Paravirtual device): a compute shader importing the draft module
    sampled a texture (slot through `nonUniform`) with a sampler, read a
    `ByteAddressBuffer` and a `StructuredBuffer<float>`, and wrote a
    `RWByteAddressBuffer`, all through `heapResource` / `heapSampler`, with
    correct results.
  - DXC keeps the non-uniform flag through `nonUniform` (checked
    2026-12-07, DXC from Vulkan SDK 1.4.363, `cs_6_8`): the texture's
    `createHandleFromHeap` has `nonUniformIndex = true`, as with
    `NonUniformResourceIndex` at the heap index; without `nonUniform` it is
    `false`.
  - On Metal, `buffer(0)` holds the push constants, `buffer(1)` the root
    constant buffer (`b1`), `buffer(2)` the two heap addresses.
  - `nonUniform(slot)`: `NonUniformResourceIndex` on D3D12 and Vulkan, the
    slot itself on Metal, because Slang reports `NonUniformResourceIndex`
    unavailable for Metal (shader-slang/slang#11970). A workaround: once
    Slang supports it on Metal, shaders call `NonUniformResourceIndex`
    again and `nonUniform` goes (docs/open-items.md).
  - Open-source, no new tool, works on every OS Slag builds on.
- **Apple's Metal Shader Converter (DXIL → metallib) probably keeps the
  contract unchanged** (not chosen; unverified). It lists SM 6.6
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

## Metal as a first-class backend (0.3.0)

- Scope: macOS (Apple silicon; Metal 4 APIs from macOS 26), CLAUDE.md §3
  and ADR 0070. Hosted CI can't test Metal 4 (see "Hosted runners").
- Shaders: a Metal `ShaderFormat` from Slang's Metal target, with slot
  accessors; heap indices unchanged.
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
Slang's Metal output with slot accessors runs on these runners (see
"Shader contract"); whether Metal Shader Converter output does is
unchecked.

## Sources

Local `slangc` 2026.18.2 runs (`-target metal`, `-target hlsl`, `-target
spirv`); temporary probe workflows on hosted macOS runners; Apple's
Metal Shader Converter page and WWDC23 session 10124; Apple documentation
(JSON) for `MTL4RenderEncoderOptions`, `MTL4CommandEncoder`,
`MTL4ComputeCommandEncoder`, `MTLRenderCommandEncoder`,
`MTLIndirectCommandBufferExecutionRange`, and "Encoding indirect command
buffers on the GPU".
