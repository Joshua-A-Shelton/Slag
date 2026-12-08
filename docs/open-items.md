# Open items

Everything left unresolved after the first full pass of the interface design
(ADRs 0001–0059), updated after the spec and driver checks of 2026-10-23.
Resolve each one, record the outcome in the ADR it names, and remove it from
this list.

## Needs a decision from the project owner

- **`samplerLodBias` name** (ADR 0074): placeholder for the capability a
  nonzero `SamplerDescriptor::mipLodBias` needs.
- **One-plane depth/stencil texture copies on Metal** (ADR 0074, "textures
  and formats"): `copyTexture` with `TextureLocation::plane` copies one
  plane on D3D12 and Vulkan, but Metal's texture-to-texture copy has no
  plane option and copies both. Options: require both planes (copy whole
  pixels) on every backend, a capability, or a buffer round trip on Metal
  (emulation, so likely not).

- **Reporting the buffer layout findings upstream** (ADR 0034, "Buffer
  layout tests"). The owner wants to understand each one before anything is
  sent. Not reported yet:
  - NVIDIA Vulkan: struct and array members of structured buffer elements
    at offset 0 (to NVIDIA);
  - invalid SPIR-V for aggregate copies out of heap constant buffers (to
    Slang);
  - overlapping offsets for a `row_major` matrix followed by a scalar (to
    Slang);
  - the DXC crash on `Load<T>`/`Store<T>` (to DXC);
  - row reads of heap constant buffer matrices, which aren't covered by
    shader-slang/slang#14541 (to Slang).
  - Metal output bit-casting `bool`s and arrays for byte address buffer `Load<T>` /
    `Store<T>` (to Slang; ADR 0074).

- **`ShaderStage::entryPoint` defaults to `"main"`** (ADR 0074), a name
  Metal reserves. For 2.0: keep the default (Metal shaders must name their
  entry points), change it, or drop it.
- **Buffer layouts on Metal** (ADR 0074, "shader path"): Slang's Metal
  output packs constant buffers differently from D3D12 (a `float3` takes 16
  bytes). Run the buffer layout tests on a Mac, then decide between shader
  rules, a Slang change, or a documented difference.

## Still to test (no public documentation found)

None for v1.0: the rest is deferred below (M8). For 2.0:

- Slang's SPIR-V carries no `NonUniform` decoration for
  `NonUniformResourceIndex` through descriptor heaps (seen 2026-12-07 in the
  bindless sample, with and without `nonUniform`; DXC keeps the flag in
  DXIL). Check whether Vulkan needs it there, then report it or note why
  not (ADRs 0034, 0073).

## Resolved on 2026-10-23

- `VK_EXT_descriptor_heap` entry points, heap limits (1,000,000 / 2048 fit),
  heap-switch cost → 0003, 0029.
- Resource heap default 262,144, maximum one line away via a constant → 0029.
- Older AMD GPUs on Windows use the D3D12 backend; revisit with the Vulkan
  1.3 fallback evaluation → CLAUDE.md §3, §14.
- CI split: hosted CI with WARP for D3D12; self-hosted GPU runner for Vulkan
  → CLAUDE.md §12.
- Maximum buffer size is a per-device value (named exception) → 0028.
- Present modes: switchable-modes query; others need `reconfigure` → 0056,
  0058.
- Sampler LOD bias constant lowered to ±14 (no baseline check) → 0033.
- Stale-pointer detection (quarantine) in validation builds → 0052.
- Vulkan Slang flags: `-capability spvDescriptorHeapEXT`,
  `-spirv-unified-descriptor-heap-stride` (shared slot index space) → 0034.
- Guaranteed format support table accepted; baseline and vertex formats
  updated → `docs/format-support.md`, 0012, 0038.
- Buffer view limits: 2^27 elements (typed, structured), 1 GiB per storage
  view → 0028.
- Slang 2026.18.2 compiles `ResourceDescriptorHeap[...]` to
  `SPV_EXT_descriptor_heap` SPIR-V that passes `spirv-val` (M0) → 0034.
- M1 spike on RADV: the heap slot stride Slag uses matches Slang's
  `-spirv-unified-descriptor-heap-stride` indexing, and `[[vk::push_constant]]`
  blocks are fed by `vkCmdPushDataEXT`, on both a 32-byte-image-descriptor
  GPU and a 64-byte one → 0029, 0034.
- All names settled: types, functions, structs, enums, constants, macros,
  files → docs/naming.md.
- Driver-reserved heap range exists; Slag hides it → 0032.
- Root constant buffer maps to push addresses; slot stays in v1 → 0044.
- Buffer descriptors are built from address ranges → 0025.
- Slang targets descriptor heaps with `-capability spvDescriptorHeapEXT` → 0034.
- `SV_StartInstanceLocation` needs Shader Model 6.8; baseline raised → 0012, 0047.
- Relaxed format casting is a separate D3D12 capability; added to baseline → 0012, 0022.
- Copy queues: textures in `Common`, no layout transitions → 0049.
- Raw buffer offset alignment: 256 bytes, no baseline check needed → 0030.
- Timestamp valid bits: per-device value (36–64) → 0051.
- `VK_KHR_present_wait`: patchy on Windows (absent on some Intel); frame
  latency stays an optional capability → 0057.

## Resolved on 2026-10-24

- WARP on the `windows-2025` GitHub runner passes the D3D12 baseline
  (Enhanced Barriers, Shader Model 6.8) and runs the M1 spike → CLAUDE.md §12.
- Sub-allocator: TLSF, 256 MB blocks (heap / 8 on small heaps), dedicated
  above half a block → 0061.

- ◐ format entries: met by RADV (RX 7900 XT, Raphael iGPU) and WARP;
  NVIDIA and Intel still unchecked (item 16 stays open for them).

## Resolved on 2026-10-24 (M8)

- 16: every ● and ◐ format entry is checked at device listing, so it holds
  on every driver Slag ran on: RADV, NVIDIA (both backends), WARP. Intel and
  Vulkan depth comparison sampling are deferred → `docs/format-support.md`.

## Resolved on 2026-10-24 (M7)

- 12: D3D12 GPU-based validation reports reads of never-written descriptors,
  one error per slot with its heap index ("Uninitialized descriptor accessed
  via direct heap indexing"), on the RTX 2070 SUPER (driver 621.01). Tested
  by "D3D12: GPU-based validation reports never-written descriptors" → 0016.
- 19: NVIDIA RTX 2070 SUPER (driver 621.01) Vulkan descriptor sizes: buffer
  16, image 32, sampler 32 bytes; driver-reserved ranges 96768 bytes
  (resource) and 512 bytes (sampler). Slag now logs these at Info when a
  Vulkan device initializes → 0029.

## Resolved on 2026-10-24 (M3)

- Slang behavior on both targets: push constants, root constant buffer at
  `register(b1)` (with `-fvk-b-shift 0 0`), `SV_VertexID` / `SV_InstanceID`
  without bases, `SV_StartInstanceLocation`; no semantic names in SPIR-V,
  so vertex attributes go by location → 0034, 0038, 0044, 0047.
- D3D12 render-pass resolve destination: ~~the RenderTarget layout works
  (debug layer clean on WARP)~~ it needs `RESOLVE_DEST`, so render-pass
  resolves were cut in M7 → 0049.
- Mixed read-only depth / writable stencil: D3D12 uses the read-only DSV
  variant plus `BIND_READ_ONLY_DEPTH`; Vulkan
  `DEPTH_READ_ONLY_STENCIL_ATTACHMENT_OPTIMAL`, with per-plane barriers →
  0049.

## Deferred past v1 (for reference, not blocking)

Hardware or toolchains Slag hasn't run on (deferred 2026-10-24, M8):

| # | Check | ADR |
|---|---|---|
| 13 | Oldest Slang version that emits descriptor-heap SPIR-V (2026.18.2 works) | 0034 |
| 14 | Intel Windows Vulkan driver support for `VK_EXT_descriptor_heap` | CLAUDE.md §3 |
| 15 | Whether every Enhanced Barriers device has resource heap tier 2 (a baseline check either way) | 0012, 0023 |
| 16b | Intel format support; Vulkan depth comparison sampling | 0022 |
| 20 | AMD D3D12 Enhanced Barriers and SM 6.8 on RDNA2 (RX 6000) | CLAUDE.md §3 |
| 21 | Which GPU generations RADV's `VK_EXT_descriptor_heap` covers | CLAUDE.md §3 |
| 23 | Descriptor-heap address-range limits; Intel values | 0028 |
| 24 | Windows on ARM and ARM64 Linux drivers against the baseline | 0070 |

Workarounds to remove when upstream fixes land:

| Workaround | Remove when | ADR |
|---|---|---|
| `nonUniform(slot)` in `slag.slang` | Slang supports `NonUniformResourceIndex` on Metal (shader-slang/slang#11970) | 0073 |
| Known-issue warnings in `BufferLayoutTests.cpp` and `testMatrixConstants`; "Toolchain still fails" tests | The warnings stop, or the tests start failing, after a Slang, DXC or NVIDIA driver update | 0034 |

Features:

Mesh shaders and ray tracing (0005), native device import and creation hooks
(0018), sparse resources (0026), external memory / OpenXR (0027), transparent
windows (0056), the Vulkan 1.3 fallback (CLAUDE.md §3).
