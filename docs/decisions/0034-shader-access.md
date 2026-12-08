# 0034 — Shader language and heap access

**Status:** Accepted (2026-10-23). Vulkan heap flags recorded; remaining
flags to be recorded.

## Decision

- **Slang** is the supported shader language and compiler, producing DXIL
  for D3D12 and SPIR-V for Vulkan from one source. HLSL via DXC and GLSL are
  not supported paths.
- Slang's **optional output flags** are used so both targets behave the
  same: matching CPU/GPU memory layout for constant and structured buffers,
  matching heap access, and push constants. The project owner has used this
  setup before; the exact flags will be recorded here and in CLAUDE.md, and
  later in a shader-compile helper.
- Shaders reach descriptors through the resource and sampler heaps by index
  (D3D12 Shader Model 6.6 heap indexing; Vulkan `VK_EXT_descriptor_heap`).
- Divergent indices must be marked non-uniform (`NonUniformResourceIndex`).
- Reading a slot as the wrong kind is undefined behavior; only
  GPU-assisted validation can catch it.
- No Slag shader header/module in v1; may be added later (e.g. typed index
  wrappers).

## Required Slang flags

| Target | Flag | Purpose |
|---|---|---|
| SPIR-V (Vulkan) | `-capability spvDescriptorHeapEXT` | Heap access through `VK_EXT_descriptor_heap` |
| SPIR-V (Vulkan) | `-spirv-unified-descriptor-heap-stride` | Index every descriptor kind with the largest descriptor stride, giving one shared slot index space (ADR 0029) |
| SPIR-V (Vulkan) | `-fvk-b-shift 0 0` | Keep D3D `b` register numbers as Vulkan bindings in set 0, so the root constant buffer at `register(b1)` is binding 1 (ADR 0044); without it Slang warns but assigns the same binding |
| SPIR-V (Vulkan) | `-fvk-use-dx-layout` | D3D12's constant and structured buffer layouts (see "Buffer layout"); without it Vulkan uses std140/std430 and offsets differ from D3D12 |

Not yet known whether flags are needed for buffer layout, push constants,
semantic names in SPIR-V, `SV_VertexID`/`SV_InstanceID` base behavior,
start-instance mapping, or the root constant buffer register. These are
tested when shaders are first built; any flags found are added here.

## Confirmed in M0

Slang 2026.18.2 compiles `ResourceDescriptorHeap[index]` with the flags
above to SPIR-V using `DescriptorHeapEXT`, `ResourceHeapEXT`, and
`SPV_KHR_untyped_pointers`, which `spirv-val --target-env vulkan1.4` accepts.
DXIL output needs DXC, so it is only built on Windows.

## Slang and descriptor heaps (checked 2026-10-23)

- Slang targets descriptor heaps with `-capability spvDescriptorHeapEXT`
  (SPIR-V capability `DescriptorHeapEXT`, built-ins `ResourceHeapEXT` /
  `SamplerHeapEXT`, via `VK_KHR_shader_untyped_pointers`).
- A third-party project reports needing Slang 2026.14.1+ and SPIRV-Tools
  2026.3+. Not yet confirmed in Slang's own release notes.
- Shaders declaring `DescriptorHeapEXT` treat heap access as non-uniform by
  default; marking uniform access can help performance.

Accepted binary formats per pipeline (DXIL, SPIR-V, Shader Model 7
SPIR-V for D3D12): pipeline design.

## Confirmed in M3 (2026-10-24)

- `[[vk::push_constant]] ConstantBuffer<T>` becomes root constants at `b0`
  on D3D12 and push data on Vulkan.
- The root constant buffer is `ConstantBuffer<T> name : register(b1);`.
- Vertex inputs carry `Location` decorations only, no semantic names, so
  vertex attributes are matched by location (ADR 0038).
- `SV_VertexID` / `SV_InstanceID` keep D3D12 values (no base vertex or
  instance) on Vulkan: Slang subtracts `BaseVertex` / `BaseInstance`, which
  needs `shaderDrawParameters` (ADR 0012). `SV_StartInstanceLocation` reads
  `BaseInstance`.

## Buffer layout (2026-10-28)

`-fvk-use-dx-layout` gives SPIR-V the layouts D3D12 uses: constant-buffer
packing rules, and packed structured buffers (a struct of a `float3` and a
`float` has a 16-byte stride; a 104-byte struct keeps its 104-byte stride).
Packed strides need Vulkan's `scalarBlockLayout`, which Vulkan 1.4 makes
mandatory; Slag enables it on every device (ADR 0012). Found by Crucible's
shader toolchain (its ADR 0047), which builds with this flag. Slag's own
`slag_add_shader` and the required-flags table above lacked it until
2026-12-07, so Slag's tests and samples compiled Vulkan shaders with
std140/std430 until then; their data happened to be float4-aligned.

## Discard (2026-11-02)

In D3D12, `discard` turns the lane into a helper: it writes nothing, but
keeps running for its neighbours' derivatives. SPIR-V 1.6 calls that
`OpDemoteToHelperInvocation`, which Slang emits for `discard` and which
needs Vulkan's `shaderDemoteToHelperInvocation`. Vulkan 1.3 requires the
feature; Slag enables it on every device (ADR 0012). Found by Crucible's
alpha-tested materials (its ADR 0052).

## Matrices in heap constant buffers (2026-12-07)

A known Slang bug: on Vulkan, matrices in a `ConstantBuffer` taken from
the resource heap read wrong. Found by `testMatrixConstants`
(`tests/shaders/Matrices.slang`), with Slang 2026.18.2 and
`-fvk-use-dx-layout`:

| Read | D3D12 | Vulkan, RADV | Vulkan, NVIDIA (RTX 2070 SUPER, 621.01) |
|---|---|---|---|
| Whole matrix | correct | correct | wrong (shader-slang/slang#14541) |
| One row (`cb.m[r]`) | correct | wrong | wrong |
| Root constant buffer (`b1`), either way | correct | correct | correct |

Element (r, c) reads float r + c on RADV and on NVIDIA whole loads (the
16-byte column stride is lost); NVIDIA row reads come back transposed. The
SPIR-V loads the matrix through an untyped `Uniform` pointer
(`OpBufferPointerEXT`, `OpUntypedAccessChainKHR`), decorated `RowMajor` /
`MatrixStride 16`.

Until Slang fixes it, shaders keep matrices out of heap constant buffers.
These read correctly on every backend tested:

- the columns as `float4` and `transpose(float4x4(c0, c1, c2, c3))`;
- a `StructuredBuffer` instead of a `ConstantBuffer`;
- the root constant buffer.

The test's Vulkan heap checks warn instead of failing, so a fixed Slang
shows up as the warnings going away. The row-read failure isn't reported to
Slang yet.
