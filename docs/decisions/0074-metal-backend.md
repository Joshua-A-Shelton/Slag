# 0074 — Metal 4 backend

**Status:** Accepted (2026-12-07); merged into `master` 2027-01-01,
shipping with Slag 0.3.0. Builds on the findings in ADR 0073 and amends
ADR 0070 and CLAUDE.md §3 for 0.3.0. Names are final (docs/naming.md).

## Decision

- **Platform:** macOS 26 and later on Apple silicon (Apple GPU family 7,
  M1 and later), through the Metal 4 API (`MTL4CommandQueue`,
  `MTL4CommandBuffer`, `MTL4ComputeCommandEncoder`, ...). Intel Macs, iOS
  and iPadOS stay out of scope; so does the pre-Metal 4 API.
- **CPU:** ARM64 becomes a supported architecture on macOS (ADR 0070 keeps
  it compile-only elsewhere).
- **Binding:** Objective-C++ (`.mm`) calling Metal directly, compiled with
  ARC only when `SLAG_BACKEND_METAL` is on. No new dependency (ADR 0061);
  metal-cpp was rejected because it is one, and it lags new Metal 4 APIs.
- **Shaders:** `ShaderFormat::Metallib`, compiled ahead of time from the
  same Slang source through Slang's Metal target and Apple's `metal`
  toolchain. `slag_add_shader` builds metallibs on macOS only. MSL source
  compiled at pipeline creation was rejected: slower pipeline creation
  than the other backends.
- **Shader contract:** the slot accessors of ADR 0073 (`slag.slang`):
  `heapResource<T>` / `heapSampler<T>` read entries of the two heaps,
  which the Metal backend keeps as GPU buffers of 8-byte entries.
  `buffer(0)` holds the push constants, `buffer(1)` the root constant
  buffer, `buffer(2)` the two heap addresses.
- **Windows:** `WindowKind::MetalLayer`; `NativeWindow::window` holds the
  `CAMetalLayer*` the app renders to. Slag never touches AppKit.
- **Shader files: `.slagmetal`** (decided 2026-12-08). Metal takes a
  compute shader's thread group size at dispatch, and Slang's Metal output
  drops `[numthreads]`, so `ShaderFormat::Metallib` data is a small
  wrapper: a text header, then the metallib.

  ```
  SLAGMETAL 1
  <entry point> <x> <y> <z>      one line per compute entry point
  <empty line>
  <metallib bytes>
  ```

  `slag_add_shader` writes it with `cmake/SlagMetalShader.cmake` from
  Slang's reflection (`threadGroupSize`); other build systems write the same
  header. Vertex and pixel entry points need no line. Rejected: a thread
  group size field in `ComputePipelineDesc` (a Metal detail in the common
  API, kept in step with the shader by hand).
- **Limits and capabilities for Metal** (decided 2026-12-08):
  - `GraphicsDeviceCapabilities::sampleMask`: Metal has no fixed-function
    sample mask, so a `GraphicsPipelineDesc::sampleMask` other than all
    ones needs it; true on D3D12 and Vulkan, false on Metal.
  - `limits::maxVertexBufferSlots` drops from 32 to 28 on every backend:
    Metal has 31 buffer indices per stage and the shader contract takes 3
    (vertex slot N is buffer index 3 + N).
  - `limits::maxVertexAttributes` drops from 32 to 31, Metal's vertex
    descriptor limit (the same reasoning, applied without a separate
    question).
- **Textures and samplers** (decided 2026-12-08):
  - 1D textures and 1D arrays have one mip and no RenderTarget usage, on
    every backend (ADR 0021): Metal has no 1D mipmaps (MSL spec §6.13).
    Rejected: a capability.
  - `GraphicsDeviceCapabilities::samplerLodBias` (named 2026-12-08): a
    nonzero `SamplerDescriptor::mipLodBias` needs it. True on D3D12 and
    Vulkan; on Metal only Apple10 GPUs have `MTLSamplerDescriptor.lodBias`.
    Rejected: cutting `mipLodBias`. `samplerReduction` is likewise Apple10
    only.
  - Metal limits unique sampler descriptions per app (996 on Apple7/8,
    500K from Apple9; identical descriptions share one sampler). The
    sampler heap keeps 2048 slots; a write Metal can't create a sampler for
    is reported through the debug callback and leaves the slot unchanged.
    Rejected: lowering `limits::maxSamplerHeapSize` to 996 everywhere.
- **Draws and render passes** (decided 2026-12-08):
  - `GraphicsDeviceCapabilities::multiDrawIndirect` (named 2026-12-08):
    one capability for a draw count above 1 and the `...IndirectCount`
    draws; false on Metal. Rejected: separate capabilities for the two,
    which are true or false together on every backend.
  - `resolveTexture` on Metal is a render pass with no draws that loads
    the MSAA layer and resolves it with `MTLStoreActionMultisampleResolve`,
    Apple's resolve path. Rejected: a capability, false on Metal.
  - The split-pass tightening from ADR 0073 applies on every backend: a
    command buffer that resumes a pass can't suspend a later one (ADR
    0046).
- **Queries** (decided 2026-12-08), Metal only; the public API doesn't
  change:
  - Occlusion: a Metal render pass takes one visibility buffer, fixed
    when the pass begins, before any `beginQuery` names a pool. Each device
    owns one 256 KB buffer (the largest visibility offset on Apple7+),
    attached to every pass in Accumulate mode; each occlusion pool owns a
    range of its 32,768 counters. Past that, `createQueryPool` returns
    `OutOfDeviceMemory` on Metal. Rejected: a portable `limits::` cap on
    every backend.
  - Timestamps: one `MTL4CounterHeap` per pool. Apple's feature set tables
    allow 32 counter heaps per process; past that, `createQueryPool`
    returns `OutOfDeviceMemory`. Rejected: one shared heap per device,
    since Apple documents no maximum heap size.
- **Swapchain** (decided 2026-12-08), Metal only; the public API doesn't
  change:
  - Images: each acquire puts the next drawable's texture behind the
    image's `Texture*` and attachment views, so pointers stay stable and
    nothing is copied. Metal hands out drawables from a pool of 2 or 3, not
    fixed images, and doesn't promise the same texture each time, so
    `native()` of a swapchain texture can change every frame. Rejected:
    Slag-owned images copied into the drawable at present (a full-screen
    copy per frame).
  - Present modes: Fifo (`displaySyncEnabled` on) and Immediate (off, may
    tear), switchable on any present; Mailbox is unsupported.
  - The library links QuartzCore (`CAMetalLayer`) and CoreGraphics (layer
    color spaces), system frameworks never named in public headers.
- **No pipeline cache** (decided 2026-12-08): Metal ignores
  `pipelineCacheData` at initialize (Info message) and
  `pipelineCacheData()` returns 0 bytes. `MTL4Archive` loads and saves only
  through files, so mapping ADR 0043's in-memory blob onto it would mean
  hidden temporary-file I/O, and macOS already caches compiled shaders per
  app. Rejected: archives through temporary files. Revisit if Metal gains
  in-memory archives.
- **API changes go into 0.3.0 together.** Metal has no multi-draw or
  GPU-count indirect and a stricter split render pass rule (ADR 0073). The
  capabilities for indirect, a portable GPU-driven commands object, and
  the split-pass tightening on every backend land in one 0.3.0 release with
  the backend, not in 0.2.x.

## Names

| Name | What |
|---|---|
| `Backend::Metal` | Backend value 2 |
| `ShaderFormat::Metallib` | Compiled Metal libraries |
| `WindowKind::MetalLayer` | A `CAMetalLayer*` in `NativeWindow::window` |
| `MetalOptions`, `BackendOptions::metal` | Backend options; empty |
| `SLAG_BACKEND_METAL` | CMake option, default on for Apple platforms |
| `src/metal/Metal*.mm`, `slag::metal` | Backend sources and namespace |
| `slag/native/Metal.h` | Interop header (ADR 0071); Objective-C++ only |
| `.slagmetal`, `SLAGMETAL 1` | Metal shader files and their header's magic line |
| `cmake/SlagMetalShader.cmake` | Writes `.slagmetal` files during the build |
| `GraphicsDeviceCapabilities::sampleMask` | The pipeline sample mask works |
| `GraphicsDeviceCapabilities::samplerLodBias` | A nonzero sampler LOD bias works |
| `GraphicsDeviceCapabilities::multiDrawIndirect` | Multi-draw and draw-count indirect work |

## Progress

- **2026-12-07, scaffold:** `SLAG_BACKEND_METAL`, the public enum values,
  and a backend that registers itself and lists Metal 4 devices with their
  info, unified memory and maximum buffer size. Every other entry point
  fails with `Unsupported` (`src/metal/MetalNotImplemented.mm`), starting
  with `initializeDevice`. Not yet: `slag/native/Metal.h` (added later), metallib output
  from `slag_add_shader`, `slag.slang`, a sample window path. CI builds it
  on `macos-26`; nothing has run on Apple silicon.
- **2026-12-07, shader path:** `shaders/slag.slang` holds the accessors
  as drafted in ADR 0073; `SLAG_SHADER_MODULE_DIR` names its folder.
  `slag_add_shader` writes `<source>.<entry>.metallib` when the Metal
  backend is on: `slangc -target metal`, then `xcrun -sdk macosx metal
  -std=metal4.0`. Every test and sample shader reads its resources through
  the accessors (the generator writes the layout shaders that way; the
  "Toolchain still fails" shaders keep the heaps, being D3D12/Vulkan
  checks). D3D12 and Vulkan output is unchanged apart from a local copy of
  the non-uniform slot in SPIR-V; the Vulkan tests pass as before on RADV.
  CI on `macos-26` (Apple metal 32023.883, preinstalled) builds all 24
  test shader metallibs; none has run yet.
  Findings:
  - Metal reserves `main`: Slang renames such an entry point `main_0`. Test
    compute shaders are now `computeMain`, and `slag_add_shader` refuses
    `main` when building metallibs. `ShaderStage::entryPoint`'s
    default, `"main"`, is dropped in 0.3.0 (owner, 2026-12-22): it has to be
    set, which validation checks.
  - **Slang's Metal constant buffer layout isn't D3D12's.** A `float3`
    takes 16 bytes in MSL, so in `{ float4 a; float3 b; float c; }` `c` is
    at byte 32 on Metal and 28 on D3D12 and Vulkan (Slang's reflection
    agrees; it has no Metal equivalent of `-fvk-use-dx-layout`). C++ structs
    shared with shaders would read differently on Metal. Slang closed
    this as not actionable in 2024 (shader-slang/slang#4627), and it has no
    plan for an alignment attribute that would help
    (shader-slang/slang#14032). Settled 2027-01-01 with a rule for shared
    structs and a build check (ADR 0034, "Structs that read the same on
    Metal").
  - Slang's Metal output bit-casts `bool`s and arrays for byte address
    buffer `Load<T>` / `Store<T>` (`as_type<bool>`, `as_type<array<…>>`),
    which Apple's compiler rejects. The generator compiles each layout
    shader for Metal and, where it finds such a cast, leaves those two paths
    out of Metal builds (Scalars, Vectors, Arrays, ArraysInStructs as of
    Slang 2026.18.2), so the buffer layout tests can't check them on Metal.
    The `bool` cast is reported as shader-slang/slang#14157 (open as of
    2026-12-08); the array cast isn't reported yet (docs/open-items.md).

- **2026-12-08, device initialization** (`src/metal/MetalDevice.mm`):
  - Queues: one `MTL4CommandQueue` per Slag queue, whatever its type.
    Every Metal queue runs render, compute and blit work, so queues are
    never shared and need no lock (ADR 0068's list is unchanged).
  - Heaps: the resource and sampler heaps are shared, write-combined
    `MTLBuffer`s of `size × 8` bytes; a third, 16-byte buffer holds their
    GPU addresses for `buffer(2)`. Metal reserves no heap range.
  - Residency: Metal 4 makes nothing resident by itself. One residency set
    per device, attached to every queue, holds the heaps; every buffer,
    texture and memory block will join it at creation, so everything stays
    resident as on D3D12 and Vulkan.
  - `queueWaitIdle` signals a per-queue `MTLSharedEvent` and waits for it;
    `deviceWaitIdle` does so for every queue.
  - `memoryBudget`: unified memory, so only `shared` is filled:
    `recommendedMaxWorkingSetSize` as the budget, `currentAllocatedSize` as
    the usage.
  - Pipeline cache data is ignored with an Info message (see Decision:
    no pipeline cache); device loss isn't detected (it will
    come from command buffer feedback at submit). Unchecked: the sampler
    count limit for argument buffers, against `samplerHeapSize`'s default
    of 2048.
- **2026-12-08, memory blocks and buffers** (`src/metal/MetalBuffer.mm`,
  `MetalDescriptors.mm`):
  - Memory kinds on unified memory: `GpuOnly` is private storage; `Upload`
    and `GpuUpload` are shared, write-combined; `Readback` is shared,
    cached. Hazard tracking is off. `gpuUploadMemory` is true, as Vulkan
    decides for integrated GPUs.
  - A memory block is a placement `MTLHeap` with its kind's options; a
    placed buffer comes from `newBufferWithLength:options:offset:`.
    Placement alignment is at least 64 KiB, D3D12's, as on Vulkan; sizes
    come from `heapBufferSizeAndAlignWithLength:options:`.
  - Residency: memory blocks and buffers with their own allocation join
    the device's residency set at creation and leave it when destroyed,
    each followed by a commit. The set isn't thread-safe, so a residency
    lock guards it (added to ADR 0068's list). Placed buffers are resident
    through their heap.
  - Buffer descriptors: the entry is the GPU address (offset included) for
    constant, raw and structured buffers, read-only or not. Typed buffers
    need texture buffer views and come with textures; until then the
    entry is cleared and an error is logged.
- **2026-12-08, command buffers, semaphores, submit**
  (`MetalCommandBuffer.mm`, `MetalSemaphore.mm`):
  - A command buffer owns an `MTL4CommandAllocator`, a reusable
    `MTL4CommandBuffer` and a three-entry `MTL4ArgumentTable`: push
    constants at 0, the root constant buffer at 1, the heap addresses at 2
    (set at `begin()`). Everything outside render passes goes to one
    compute encoder, opened on demand (copies included).
  - Push constants: Metal 4 has no inline data, so `pushConstants` fills a
    128-byte shadow, copied into a 256-byte-aligned slot of a shared ring
    when a draw or dispatch needs it (`flushPushConstants`). The ring's
    64 KiB chunks join the residency set and are kept across `reset()`.
  - Barriers: Metal 4 orders stages, not resources, and has no layouts, so
    each global, buffer or texture barrier becomes a stage barrier (sync
    scopes mapped to vertex, fragment, dispatch and blit stages). With a
    compute encoder open it is a queue-stage barrier (earlier encoders)
    plus an encoder-stage barrier (this one) and one for later encoders;
    otherwise it waits, merged, for the next encoder of the kind that needs
    it or the command buffer's end (see "On an M4"). Writes before the
    barrier get device visibility.
  - Submit: ADR 0049's boundary is the queue's event, signalled and then
    waited on before anything else, so a submit starts after all earlier
    work. Then semaphore waits, one `commit` of every command buffer (as
    split passes need), and semaphore signals. Any command buffer error
    reported by the commit feedback marks the device lost.
  - Semaphores are `MTLSharedEvent`s. `waitSemaphores` checks the values,
    then waits on a dispatch semaphore that an event listener signals as
    each event reaches its value (Metal waits on one event at a time).
  - Not yet: render passes, draws, dispatches (they need pipelines), texture
    copies, queries.
- **2026-12-08, pipelines** (`MetalPipeline.mm`, `MetalFormats.mm`):
  - Both kinds are built by one `MTL4Compiler` per device from
    `MTL4LibraryFunctionDescriptor`s (the metallib after the header, the
    entry point by name). Compute pipelines keep the header's thread group
    size for `dispatch` and `dispatchIndirect`.
  - Graphics pipelines: color formats, blending, write masks, alpha to
    coverage, sample count, topology class and the vertex descriptor go in
    the pipeline. Vertex attributes use Slang's `attribute(N)` numbering
    (declaration order, as `VertexAttribute::location`); every layout has a
    dynamic stride, set with the vertex buffers. Depth/stencil state is an
    `MTLDepthStencilState` made with the pipeline; cull mode, winding, fill
    mode, depth clip and depth bias are kept for the render encoder to set
    when the pipeline is bound.
  - `bindPipeline` remembers the pipeline; a dispatch sets it on the compute
    encoder if needed and flushes push constants first.
  - The test and sample shader loaders read `.slagmetal` files too, so the
    compute tests can run on a Mac.
  - `MTL4RenderPipelineDescriptor` has no depth/stencil formats (checked
    2026-12-08): Metal 4 takes them from the render pass.
  - Not yet: no pipeline cache.

- **2026-12-08, textures and formats** (`MetalTexture.mm`,
  `MetalDescriptors.mm`, `MetalFormats.mm`):
  - Format support is a table of what the Apple7 family supports (Apple's
    Metal feature set tables), adjusted per device: 32-bit float filtering
    (`supports32BitFloatFiltering`), depth filtering from Apple9, sample
    counts, read-write tier 2 for `ShaderWriteLoad`, and BC compression.
    Devices that miss the guaranteed formats are skipped, as elsewhere.
  - Textures are private storage, placed with `newTextureWithDescriptor:
    offset:` or in their own allocation, with D3D12's placement alignments.
    Castable formats and stencil formats add `PixelFormatView` usage;
    shader-written textures of an atomics format add `ShaderAtomic`.
  - Attachment views hold the texture, or a whole-texture view in another
    format; the render pass picks the level and slices.
  - Texture and typed buffer slots use one `MTLTextureViewPool` with a view
    per resource slot (`setTextureView:descriptor:atIndex:`,
    `setTextureViewFromBuffer:...`); the heap entry is the view's
    `MTLResourceID`. Stencil reads use an `X32_Stencil8` view. Sampler
    slots hold retained `MTLSamplerState`s (`supportArgumentBuffers`).
  - Copies use the compute encoder's blit commands; buffer copies of a
    depth/stencil texture pick the plane with `MTLBlitOption`. Texture-to-
    texture copies have no plane option, so they take whole texels on every
    backend (decided 2026-12-08, ADR 0048; rejected: a capability, or a
    buffer round trip on Metal).
  - To check on a Mac: whether the view pool needs residency; buffer copy
    image strides for non-3D textures (0 is passed); typed buffer views'
    row length.

- **2026-12-08, render passes and draws** (`MetalRendering.mm`):
  - Each `beginRendering` ends the compute encoder and opens one
    `MTL4RenderCommandEncoder` from an `MTL4RenderPassDescriptor`, with
    `Suspending` / `Resuming` options for split passes. It binds the
    command buffer's argument table to the vertex and fragment stages,
    applies barriers held for it, and sets the full viewport and scissor.
  - Attachment views are texture views of exactly their mip and layers,
    rendered from level 0, slice 0 (cube faces as 2D layers). 3D textures
    have no 2D views, so their passes name the level and depth plane.
  - State D3D12 and Vulkan keep across passes (blend constant, stencil
    reference, bound pipeline) is set again on each new encoder. A draw
    sets the pipeline with its depth/stencil and rasterizer state when it
    changed, then flushes push constants.
  - Vertex buffers are argument table entries from index 3, with
    `setAddress:attributeStride:atIndex:`; the table has room for 31
    buffers. The index buffer is kept and passed with each indexed draw;
    `firstIndex` offsets its address (Metal 4 has no index start).
  - Indirect draws: one Metal call each (`multiDrawIndirect` is false).
  - `resolveTexture` is a render pass with no draws (see Decision);
    `BarrierSync::Resolve` maps to the fragment stage.
  - Depth bounds (added later the same day): `depthBounds` is true on
    Apple10. Metal's test is render encoder state with no enable,
    `setDepthTestMinBound:maxBound:`, off at [0, 1]; each draw sets the
    recorded bounds if its pipeline has the test and [0, 1] if not, only
    when they change. Bounds persist across passes as on D3D12. A new test,
    "the depth bounds test compares the stored depth", runs on every
    backend: Apple documents the stored depth but doesn't say so outright.
  - To check on a Mac: layered rendering into 3D textures from a depth
    plane above 0; texture views of the same format without
    `PixelFormatView` usage.

- **2026-12-08, queries** (`MetalQueryPool.mm`; see Decision):
  - Occlusion: `beginQuery` sets `MTLVisibilityResultModeCounting` at the
    query's counter, `endQuery` disables it. Pool creation zeroes its range
    on the CPU (the buffer is shared memory). A resolve waits for the
    fragment stage, copies the counts, then zeroes the range, since passes
    accumulate; later passes in the command buffer wait for the zeroing.
  - Timestamps: outside render passes, a compute encoder of their own
    (since 2027-01-01, see "On an M4"); inside one, the render encoder's
    precise timestamp after the fragment stage.
    `resolveCounterHeap` orders after nothing by itself, so a compute
    encoder that waits for all earlier stages signals a per-command-buffer
    fence that the resolve waits on. Pools reject devices whose resolved
    entries aren't 8 bytes.
  - `timestampFrequency` is `queryTimestampFrequency`; `calibrateTimestamps`
    is `sampleTimestamps:gpuTimestamp:`, whose CPU time is Mach absolute
    time in nanoseconds plus the time asleep, which it leaves out (so it
    matches `steady_clock` on Apple platforms; see "On an M4").
    `copyQueueTimestamps` and `timestampCalibration` are true.
  - To check on a Mac: that Counting mode gives exact sample counts; that
    the fragment-stage barrier covers visibility results; that attaching
    the visibility buffer to every pass costs nothing measurable; that
    `sampleTimestamps` shares the counter heaps' clock and units.

- **2026-12-08, swapchain** (`MetalSwapchain.mm`; see Decision):
  - The layer gets the device, pixel format, `drawableSize` (the
    swapchain size), `maximumDrawableCount` (the image count, 2 or 3; 3 for
    more) and `framebufferOnly = NO` (images are copy destinations). Formats:
    `B8G8R8A8Unorm`, `R10G10B10A2Unorm` and `R16G16B16A16Float`;
    `R8G8B8A8Unorm` isn't a layer format. Color spaces: sRGB, ITU-R 2100
    PQ (Hdr10) and extended linear sRGB (ScRgbLinear), the HDR ones with
    `wantsExtendedDynamicRangeContent`.
  - Acquire: `nextDrawable` (it waits up to a second; nil is `OutOfDate`).
    Images are handed out in turn. A drawable of another size is dropped
    (`OutOfDate`); a layer whose bounds no longer match is `Suboptimal`.
    sRGB views of drawable textures are cached per texture (sRGB casts need
    no `PixelFormatView` usage).
  - Submits that list the swapchain call `waitForDrawable:` before their
    commit; present calls `signalDrawable:` on the swapchain's queue, then
    `present`. The layer's residency set is added to that queue.
  - Frame latency (`frameLatency` is true): presented handlers signal a
    dispatch semaphore; `waitForNextFrame` waits until present N − n has
    been shown, as on Vulkan.
  - HDR metadata: `CAEDRMetadata` HDR10 from H.265's mastering display and
    content light level messages; optical output scale 80 for scRGB, 100
    for PQ.
  - Samples get a `CAMetalLayer` from SDL (`SDL_Metal_CreateView`) and take
    `--backend metal`.
  - To check on a Mac: whether `drawableSize` follows the layer's bounds by
    itself; whether drawable textures recur (the sRGB cache); whether
    presented handlers run for dropped frames (else `waitForNextFrame`
    times out); setting layer properties off the main thread; HDR metadata
    with PQ content (Apple documents it for linear float content);
    `layer.residencySet`.

- **2026-12-08, native interop** (`slag/native/Metal.h`, `MetalNative.mm`;
  names settled 2026-12-08, docs/naming.md): `slag::metal::native` for
  every object but the instance (ADR 0071 has the mapping). Struct members
  are `__unsafe_unretained`, so they're trivial with and without ARC and
  the header works in either. `NativeTests.cpp` builds as Objective-C++
  when the Metal backend is on.

- **2026-12-08, defragmentation** (`MetalDefragmentation.mm`): swaps the
  `MTLBuffer` (with its mapped pointer and GPU address), `MTLTexture`, and
  attachment view target. A pass's copies are whole-resource blits on the
  compute encoder, every mip, layer and plane at once; Metal has no layouts,
  and the submit boundary (ADR 0049) orders them after every earlier use.
  To check on a Mac: whole-texture blits of depth/stencil and MSAA
  textures.

## Testing

Hosted macOS runners have no Metal 4 (ADR 0073, "Hosted runners"): CI
builds the backend and runs the GPU-free tests there. Backend tests and
samples run by hand on Apple silicon, as Vulkan's do on real GPUs
(CLAUDE.md §12).

`tools/run-mac-tests.sh` makes a run on someone else's Mac one command:
it pulls the branch, installs what's missing (the Metal toolchain, CMake
and Ninja through Homebrew, and CI's pinned Slang, checked by SHA-256),
builds and tests both presets, and zips the logs, JUnit results, failed
image checks and crash reports onto the Desktop. macOS CI checks that it
parses under the bash 3.2 macOS ships.

Backend tests are registered for Metal wherever the backend implements
what they use, so a run on a Mac checks the notes marked "To check on a
Mac" above; "multi-layer passes clear 3D slices and array layers" covers
layered rendering; the pipeline cache test passes with Metal's empty blob.
Buffer layouts that differ on Metal warn instead of failing (ADR 0034).
Not registered: indirect draws with a GPU count (`multiDrawIndirect` is
false). Swapchains have only
one backend test, for the formats a transparent one refuses on Metal (ADR
0076); the samples, run with `--backend metal`, cover them.

### First run on Apple silicon (2026-12-15, commit 3aa006c)

An M1 Pro, macOS 26.7, Xcode 27.3, through `tools/run-mac-tests.sh`:
103 of 112 tests passed in debug, 99 of 107 in release. Every test not
listed below passed, including the "To check on a Mac" notes they cover.

- **Vertex buffer strides.** The argument tables lacked
  `supportAttributeStrides`, so `setAddress:attributeStride:atIndex:`
  wrote past them (Metal doesn't check). The textured scene test got wrong
  vertices, and the three samples that bind vertex buffers (triangle,
  textured_quad, render_graph) crashed with heap corruption ("memory
  corruption of free block"); the three that don't passed. Fixed.
- **Depth-stencil labels.** `MTLDepthStencilDescriptor` asserts on a nil
  label, which pipelines without a debug name set; four render tests
  aborted. Fixed.
- **Timestamp calibration.** `sampleTimestamps` gives the GPU time in
  nanoseconds, not counter heap ticks (24 MHz here), so calibrations were
  41.7 times too large. Converted to ticks. Fixed.
- **Timestamp resolves run before their timestamps.**
  `resolveCounterHeap` reads the heap before a command buffer
  `writeTimestampIntoHeap` after a copy has landed: the first round
  resolved 0 for its end timestamp, and the next round resolved the
  previous round's. The resolve's fence covers encoder work only. Changed
  below.
- **DeferredDestroyer test:** one of its objects wasn't created; a bug in
  the test (below).

### On an M4 (2027-01-01, commit 74df145)

macOS 26.6.1, Xcode 27.3. 112 of 114 tests passed in debug, 107 of 109 in
release, all six samples among them, which confirms the fixes above. Found
and changed:

- **Split render passes lost the device.** Any compute encoder, even an
  empty one, after a resumed render pass in the same command buffer causes
  a GPU address fault; in a later command buffer of the same commit it
  works, as do later render passes. API validation reports nothing. Now a
  rule on every backend (ADR 0046). `resolveTexture` is a render pass on
  Metal, so it stays allowed.
- **Timestamps came late under GPU load.** With other programs using the
  GPU, the command buffer's `writeTimestampIntoHeap` put the start of a
  copy so late that 101 of 180 copies of 16 MB seemed to take under 300 us,
  some 3 us. An encoder timestamp with no work before it is no better
  (developer.apple.com/forums/thread/835743). `writeTimestamp` outside a
  pass now opens its own compute encoder: a barrier after all earlier work,
  a 4-byte fill, a precise timestamp, and a barrier that holds later work
  until then. 0 of 270 were wrong; without the last barrier, 26 of 270. So
  on Metal a timestamp costs an encoder and a full wait between the work
  before and after it. Whether this also cures the zeros seen on the M1
  Pro is unknown: that machine is no longer available for testing.
- **Barriers were dropped.** One recorded with a compute encoder open
  ordered only that encoder's later work, and one recorded last in a
  command buffer was discarded, though Slag's barriers order everything
  later in the submit. Work after a render pass, or in the next command
  buffer, read old data 19 or 20 times in 20. Barriers on an open compute
  encoder now also add a `barrierAfterStages:beforeQueueStages:` for later
  encoders, and barriers still held when a command buffer ends (or a pass
  suspends) go into one, in an empty compute encoder if none is open. That
  encoder faults after a resumed pass, so barriers aren't allowed there
  (ADR 0046). "barriers reach later passes and command buffers" tests this
  on every backend.
- **Lost devices went unreported.** Metal calls a commit feedback handler
  only for the first commit that uses an `MTL4CommitOptions`, and Slag
  reused one per queue. Each submit now makes its own, and `shutdown()`
  waits for the handlers still to come.
- **Lost devices left waits hanging** (2027-01-02). Nothing in Metal
  says a failed device's events still complete, and the cause was dropped. The
  handler now passes the error on, and wakes every blocked wait: semaphores,
  `waitIdle`, `waitForNextFrame`, and shutdown's wait for handlers (ADR
  0054). Handlers reach the device through a link that shutdown cuts, as a
  lost device's may run after it.
- **Calibrations drifted after sleep.** Metal's CPU timestamp is Mach
  absolute time, which stops while the Mac sleeps, and `steady_clock`
  doesn't: after a 30-second sleep, GPU times came out 25.7 s early.
  `calibrateTimestamps` now adds the time asleep (`CLOCK_MONOTONIC_RAW`
  minus `CLOCK_UPTIME_RAW`).
- **DeferredDestroyer test:** the test's own allocator passed
  `aligned_alloc` an alignment below a pointer's, which macOS rejects.
