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

## Structs that read the same on Metal (2027-01-01)

Metal lays out constant buffers and push constants differently from D3D12
and Vulkan. For a struct that reads the same everywhere:

- Use `float4` instead of `float3`, and `uint` instead of `bool` (in
  structured buffers too).
- Start `float2` at a multiple of 8 bytes, and `float4`, matrices, arrays
  and nested structs at a multiple of 16. The same goes for `int` and
  `uint` vectors.
- Give array elements and nested structs sizes that are multiples of 16
  bytes.
- Use matrices whose columns (rows, if `row_major`) have 3 or 4 values, and
  start whatever follows at a multiple of 16.

Structured buffers otherwise match everywhere. Found by running the buffer
layout tests on an M4: Slang follows Metal's own rules, where a `float3`
takes 16 bytes, a `bool` 1, and arrays and structs aren't aligned to 16. Its
data layout arguments (`ConstantBuffer<T, ScalarDataLayout>`) change nothing
there.

With the Metal backend on, `slag_add_shader` compares Slang's reflection for
Metal and HLSL and fails the build where a member starts at another byte, an
array's or matrix's spacing differs, or a `bool` appears
(`cmake/SlagLayoutCheck.cmake`). A `float3` with nothing packed after it
passes, as it reads correctly. `ALLOW_LAYOUT_DIFFERENCES` skips the check. It
can't see constant buffers read from the resource heap, which Slang's
reflection leaves out, or `bool`s in structured buffers; those rely on the
rule. Projects without Metal aren't checked.

Rejected: a shader wrapper that reads constants as structured buffers on
Metal (a new way to declare them, and only part of the differences fixed);
rewriting Slang's Metal output during the build (fragile).

## Buffer layout tests (2026-12-07)

`BufferLayoutTests.cpp` reads every leaf of twelve type groups (scalars,
vectors, matrices, `row_major` matrices, arrays, matrix arrays, `row_major`
matrix arrays, structs, nested structs, arrays of structs, arrays in
structs, and a portable struct; `tests/shaders/Layout*.slang`). Each group
is read through every path a shader has to buffer data:

- heap and root constant buffers, leaf by leaf and copied whole;
- structured buffer element 1, leaf by leaf and copied whole;
- `ByteAddressBuffer` `Load<T>`;
- push constants, when the group fits;
- a structured buffer store and a `Store<T>`.

Every value must come from the offset D3D12's rules give it. Expected
offsets come from the HLSL packing rules, not from Slang's reflection.
`tests/backend/GenerateBufferLayoutTests.py` writes the shaders and the
offset table. Run it by hand after changing the groups; it reports where
Slang's reflection disagrees.
spirv-val now runs with `--scalar-block-layout`, which `-fvk-use-dx-layout`
needs.

Results with Slang 2026.18.2 and DXC 1.9.2609.5, on D3D12 and Vulkan on an
RTX 2070 SUPER (621.01) and Vulkan on RADV:

| Finding | Where | Test handling |
|---|---|---|
| `row_major` is dropped on arrays of matrices (`row_major float2x4 g[2]` is laid out column-major); open as shader-slang/slang#13390 | every backend | `RowMajorArrays` warns |
| Heap constant buffer matrices read wrong (the section above) | Vulkan | heap paths of the matrix groups warn |
| Struct and array members of a structured buffer element read and write at offset 0 within their parent. Scalars, vectors and matrices are right. The SPIR-V is valid and RADV runs it correctly, so this looks like a driver bug | NVIDIA Vulkan | structured paths of `Arrays`, `Structs`, `NestedStructs`, `StructArrays` warn |
| Copying a struct or array out of a heap constant buffer gives invalid SPIR-V ("Base in OpAccessChain must be a pointer"). Leaf-by-leaf reads work | Vulkan (compile) | `LayoutKnownFailure<group>.slang` |
| A `row_major` matrix with a partly filled last row followed by a scalar gives overlapping offsets, which is invalid SPIR-V. Column-major is fine | Vulkan (compile) | `LayoutKnownFailureRowMajorPacking.slang` |
| DXC crashes (access violation) on `Load<T>`/`Store<T>` of `struct { float a[3]; float2 b[2]; float c; float3 d[2]; float3x3 e[2]; }`; removing any one member avoids it | D3D12 (compile) | `LayoutKnownFailureDxcArrays.slang` |
| Constant buffers and push constants follow Metal's layout, `bool` takes 1 byte, and `Load<T>`/`Store<T>` of bools and arrays don't compile (section above, ADR 0074) | Metal | every group but `Portable` warns on those paths |
| A structured buffer store of a copied element moves a bool's 32-bit word unchanged, where every read gives 1 | every backend | expected behavior |

The compile failures are CTest tests named "Toolchain still fails: ...",
marked `WILL_FAIL`. They start failing when the toolchain is fixed, as the
GPU test's warnings go away.

Until these are fixed, shaders should:

- keep matrices out of heap constant buffers (section above);
- read heap constant buffers leaf by leaf;
- use `row_major` only on single matrices, or wrap each one in a struct
  before making an array;
- on NVIDIA Vulkan, read structs with nested aggregates through
  `ByteAddressBuffer` `Load<T>`/`Store<T>`, which places them correctly.

None of these is reported upstream yet, apart from #13390 and #14541.
