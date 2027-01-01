#!/usr/bin/env python3
"""Generates Slag's buffer layout tests (ADR 0034): one Slang shader per type
group (tests/shaders/Layout*.slang), the known-failure shaders, and the C++
table of expected leaf offsets (tests/backend/BufferLayoutTables.h).

Run by hand after changing the groups below; the generated files are
committed and the build never runs this. Needs slangc on PATH (for the
reflection cross-check) and formats the table with clang-format if found.

Expected offsets follow D3D12's HLSL rules (constant buffer packing, and
packed structured layout), not Slang's reflection. Where Slang's reflection
disagrees it prints REFLECTION DISAGREES, which is a toolchain bug to record
in ADR 0034 (RowMajorArrays is one)."""
import json, os, re, shutil, subprocess, sys, tempfile

_root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
OUT_SHADERS = OUT_KNOWN = os.path.join(_root, "tests", "shaders")
OUT_TABLE = os.path.join(_root, "tests", "backend", "BufferLayoutTables.h")

# --- type model -----------------------------------------------------------
class Scalar:
    def __init__(s, name): s.name = name                # float, int, uint, bool
class Vector:
    def __init__(s, name, n): s.name, s.n = name, n
class Matrix:
    def __init__(s, rows, cols, rowMajor=False): s.rows, s.cols, s.rowMajor = rows, cols, rowMajor
class Array:
    def __init__(s, elem, n): s.elem, s.n = elem, n
class Struct:
    def __init__(s, name, fields): s.name, s.fields = name, fields   # [(name, type)]

def F(): return Scalar("float")
def V(n, base="float"): return Vector(base, n)

def decl(t):
    if isinstance(t, Scalar): return t.name
    if isinstance(t, Vector): return f"{t.name}{t.n}"
    if isinstance(t, Matrix): return ("row_major " if t.rowMajor else "") + f"float{t.rows}x{t.cols}"
    if isinstance(t, Struct): return t.name
    raise ValueError(t)

def field_decl(name, t):
    if isinstance(t, Array):
        return f"{decl(t.elem)} {name}[{t.n}];"
    return f"{decl(t)} {name};"

# --- HLSL layout rules ----------------------------------------------------
def base_size(t):  # bytes of the type's data
    if isinstance(t, Scalar): return 4
    if isinstance(t, Vector): return 4 * t.n
    raise ValueError

def cb_layout(t):
    """(size, align16) under constant buffer packing; leaves via cb_leaves."""
    if isinstance(t, (Scalar, Vector)): return base_size(t)
    if isinstance(t, Matrix):
        n, m = (t.rows, t.cols) if t.rowMajor else (t.cols, t.rows)  # n registers of m floats
        return (n - 1) * 16 + 4 * m
    if isinstance(t, Array):
        es = cb_layout(t.elem)
        return (t.n - 1) * ((es + 15) // 16 * 16) + es
    if isinstance(t, Struct):
        off = 0
        for name, ft in t.fields:
            off = cb_place(off, ft) + cb_layout(ft)
        return off

def cb_place(off, t):
    """Offset a member of type t lands at when the previous member ended at off."""
    if isinstance(t, (Matrix, Array, Struct)):
        return (off + 15) // 16 * 16
    size = base_size(t)
    if off // 16 != (off + size - 1) // 16:   # would straddle a 16-byte register
        return (off + 15) // 16 * 16
    return off

def sb_size(t):
    if isinstance(t, (Scalar, Vector)): return base_size(t)
    if isinstance(t, Matrix): return 4 * t.rows * t.cols
    if isinstance(t, Array): return t.n * sb_size(t.elem)
    if isinstance(t, Struct): return sum(sb_size(ft) for _, ft in t.fields)

# Leaves: (path expression suffix, kind, cbOffset, sbOffset)
def leaves(t, expr, cb, sb, out):
    if isinstance(t, Scalar):
        out.append((expr, t.name, cb, sb))
    elif isinstance(t, Vector):
        for i in range(t.n):
            out.append((f"{expr}.{'xyzw'[i]}", t.name, cb + 4 * i, sb + 4 * i))
    elif isinstance(t, Matrix):
        for r in range(t.rows):
            for c in range(t.cols):
                if t.rowMajor:
                    cbo, sbo = cb + r * 16 + c * 4, sb + (r * t.cols + c) * 4
                else:
                    cbo, sbo = cb + c * 16 + r * 4, sb + (c * t.rows + r) * 4
                out.append((f"{expr}[{r}][{c}]", "float", cbo, sbo))
    elif isinstance(t, Array):
        cs = (cb_layout(t.elem) + 15) // 16 * 16
        ss = sb_size(t.elem)
        for i in range(t.n):
            leaves(t.elem, f"{expr}[{i}]", cb + i * cs, sb + i * ss, out)
    elif isinstance(t, Struct):
        co, so = 0, 0
        for name, ft in t.fields:
            co = cb_place(co, ft)
            leaves(ft, f"{expr}.{name}", cb + co, sb + so, out)
            co += cb_layout(ft)
            so += sb_size(ft)

def structs_in(t, acc):
    if isinstance(t, Array): structs_in(t.elem, acc)
    elif isinstance(t, Struct):
        for _, ft in t.fields: structs_in(ft, acc)
        if t.name not in [s.name for s in acc]: acc.append(t)
    return acc

def has_aggregate(t):
    return any(isinstance(ft, (Array, Struct)) for _, ft in t.fields)

# --- groups ---------------------------------------------------------------
Inner = Struct("Inner", [("a", F()), ("b", V(2))])
Deep = Struct("Deep", [("a", V(3)), ("b", Scalar("uint"))])
Middle = Struct("Middle", [("a", F()), ("d", Deep), ("b", V(2))])
WithArray = Struct("WithArray", [("a", Array(F(), 2)), ("b", V(3))])
Light = Struct("Light", [("a", V(4)), ("b", V(2, "int")), ("c", F()), ("d", Scalar("uint"))])
groups = [
    ("Scalars", [("a", F()), ("b", Scalar("int")), ("c", Scalar("uint")), ("d", Scalar("bool"))]),
    ("Vectors", [("a", F()), ("b", V(2)), ("c", F()), ("d", V(3)), ("e", F()), ("f", V(4)),
                 ("g", V(2, "int")), ("h", V(3, "uint")), ("i", V(2, "bool"))]),
    ("Matrices", [("a", Matrix(2, 2)), ("b", Matrix(2, 3)), ("c", Matrix(3, 2)), ("d", Matrix(3, 3)),
                  ("e", Matrix(3, 4)), ("f", Matrix(4, 3)), ("g", Matrix(4, 4)), ("h", F())]),
    ("RowMajor", [("a", Matrix(3, 4, True)), ("b", Matrix(4, 3, True)), ("c", Matrix(2, 2, True)), ("d", V(4))]),
    # Split in two: DXC crashes on Load<T>/Store<T> of all of them in one struct
    # (LayoutKnownFailureDxcArrays.slang).
    ("Arrays", [("a", Array(F(), 3)), ("b", Array(V(2), 2)), ("c", F()), ("d", Array(V(3), 2)),
                ("f", Array(Scalar("uint"), 2))]),
    ("MatrixArrays", [("e", Array(Matrix(3, 3), 2)), ("h", F())]),
    # Slang drops row_major on arrays of matrices (shader-slang/slang#13390),
    # so this group is a known failure on every backend.
    ("RowMajorArrays", [("g", Array(Matrix(2, 4, True), 2)), ("h", F())]),
    ("Structs", [("x", F()), ("i", Inner), ("y", F())]),
    ("NestedStructs", [("x", F()), ("m", Middle), ("y", F())]),
    ("StructArrays", [("x", F()), ("i", Array(Inner, 3)), ("y", F())]),
    ("ArraysInStructs", [("w", WithArray), ("y", F())]),
    # Follows ADR 0034's rule for structs that read the same on Metal too.
    ("Portable", [("a", Array(Light, 2)), ("b", Matrix(3, 3))]),
]

PUSH_LIMIT = 128
PUSH_HEADER = 16  # path, src, dst, out: then T starts on a new register

def emit_leaf(expr, kind):
    if kind == "bool":
        return f"put(uint({expr}));"
    return f"put(asuint({expr}));"

def gen_group(name, fields, metalGuard=False):
    T = Struct(name, fields)
    lv = []
    leaves(T, "", 0, 0, lv)
    cbSize = cb_layout(T)
    sbSize = sb_size(T)
    pushFits = PUSH_HEADER + cbSize <= PUSH_LIMIT
    aggregate = has_aggregate(T)
    decls = []
    for s in structs_in(T, []):
        body = "\n".join("    " + field_decl(n, ft) for n, ft in s.fields)
        decls.append(f"struct {s.name}\n{{\n{body}\n}};")
    leaf_code = lambda base: "\n".join(f"        {emit_leaf(base + e, k)}" for e, k, _, _ in lv)
    push_t = f"    {name} t;\n" if pushFits else ""
    # Slang's Metal output bit-casts some types for Load<T>/Store<T> (bools,
    # arrays), which MSL rejects (ADR 0074): those paths are left out of
    # Metal builds where needs_metal_guard finds such a cast.
    def not_on_metal(stmt):
        if not metalGuard:
            return f"        {stmt}"
        return f"""        __target_switch
        {{
        case metal: break; // Slang emits an invalid as_type (ADR 0074)
        default: {stmt} break;
        }}"""
    src = f"""// Generated by tests/backend/GenerateBufferLayoutTests.py: reads every leaf of
// {name} through each path (BufferLayoutTests.cpp, ADR 0034).

import slag;

{chr(10).join(decls)}

struct PushConstants
{{
    uint path;
    uint src;
    uint dst;
    uint out;
{push_t}}};

[[vk::push_constant]] ConstantBuffer<PushConstants> g_push;
ConstantBuffer<{name}> g_root : register(b1);

static uint g_count = 0;
void put(uint word)
{{
    RWByteAddressBuffer out = heapResource<RWByteAddressBuffer>(g_push.out);
    out.Store(g_count * 4, word);
    g_count++;
}}

void emitCopy({name} t)
{{
{leaf_code("t").replace("        ", "    ")}
}}

[numthreads(1, 1, 1)]
void computeMain(uint3 id : SV_DispatchThreadID)
{{
    ConstantBuffer<{name}> heap = heapResource<ConstantBuffer<{name}>>(g_push.src);
    StructuredBuffer<{name}> structured = heapResource<StructuredBuffer<{name}>>(g_push.src);
    ByteAddressBuffer raw = heapResource<ByteAddressBuffer>(g_push.src);
    switch (g_push.path)
    {{
    case 0: // heap constant buffer, leaf by leaf
{leaf_code("heap")}
        break;
"""
    if not aggregate:
        src += """    case 1: // heap constant buffer, copied whole
        emitCopy(heap);
        break;
"""
    src += f"""    case 2: // root constant buffer, leaf by leaf
{leaf_code("g_root")}
        break;
    case 3: // root constant buffer, copied whole
        emitCopy(g_root);
        break;
    case 4: // structured buffer element 1, leaf by leaf
{leaf_code("structured[1]")}
        break;
    case 5: // structured buffer element 1, copied whole
        emitCopy(structured[1]);
        break;
    case 6: // byte address buffer, Load<T> at byte 16
{not_on_metal(f"emitCopy(raw.Load<{name}>(16));")}
        break;
"""
    if pushFits:
        src += f"""    case 7: // push constants, leaf by leaf
{leaf_code("g_push.t")}
        break;
    case 8: // push constants, copied whole
        emitCopy(g_push.t);
        break;
"""
    src += f"""    case 9: // structured buffer store: element 1 copied to element 1
    {{
        RWStructuredBuffer<{name}> dst = heapResource<RWStructuredBuffer<{name}>>(g_push.dst);
        dst[1] = structured[1];
        break;
    }}
    case 10: // byte address buffer Store<T> at byte 16
    {{
        RWByteAddressBuffer dst = heapResource<RWByteAddressBuffer>(g_push.dst);
{not_on_metal(f"dst.Store<{name}>(16, raw.Load<{name}>(16));")}
        break;
    }}
    default:
        break;
    }}
}}
"""
    known = None
    if aggregate and name != "Portable": # the other groups cover the failure
        known = f"""// Generated by tests/backend/GenerateBufferLayoutTests.py.
// Copies {name} whole out of a heap constant buffer. Slang
// 2026.18.2 emits invalid SPIR-V for it (ADR 0034); a CTest test expects the
// compile or spirv-val to fail, so a fixed Slang shows up as that test failing.

{chr(10).join(decls)}

struct PushConstants
{{
    uint src;
    uint out;
}};

[[vk::push_constant]] ConstantBuffer<PushConstants> g_push;

[numthreads(1, 1, 1)]
void main(uint3 id : SV_DispatchThreadID)
{{
    ConstantBuffer<{name}> heap = ResourceDescriptorHeap[g_push.src];
    RWStructuredBuffer<{name}> out = ResourceDescriptorHeap[g_push.out];
    out[0] = heap;
}}
"""
    return T, lv, cbSize, sbSize, pushFits, aggregate, src, known

def check_reflection(T, name, src):
    """Asserts top-level and nested field offsets against Slang's HLSL reflection."""
    with tempfile.TemporaryDirectory() as d:
        p = os.path.join(d, "s.slang")
        open(p, "w").write(src)
        j = os.path.join(d, "r.json")
        subprocess.run(["slangc", p, "-I", os.path.join(_root, "shaders"), "-target", "hlsl", "-entry", "computeMain", "-stage", "compute",
                        "-reflection-json", j, "-o", os.path.join(d, "o.hlsl")], check=True, capture_output=True)
        refl = json.load(open(j))
    params = {p_["name"]: p_ for p_ in refl["parameters"]}
    rt = params["g_root"]["type"]["elementType"]
    def walk(t, rtype, cbBase, path):
        co = 0
        for (fname, ft), rf in zip(t.fields, rtype["fields"]):
            co = cb_place(co, ft)
            got = rf["binding"]["offset"]
            if got != co:
                print(f"REFLECTION DISAGREES {name}{path}.{fname}: cb offset {co} by HLSL rules, Slang {got}")
            if isinstance(ft, Struct):
                walk(ft, rf["type"], cbBase + co, path + "." + fname)
            if isinstance(ft, Array):
                stride = rf["type"].get("uniformStride")
                exp = (cb_layout(ft.elem) + 15) // 16 * 16
                if stride != exp:
                    print(f"REFLECTION DISAGREES {name}{path}.{fname}: cb array stride {exp} by HLSL rules, Slang {stride}")
                if isinstance(ft.elem, Struct):
                    walk(ft.elem, rf["type"]["elementType"], 0, path + "." + fname + "[]")
            co += cb_layout(ft)
    walk(T, rt, 0, "")

# MSL's as_type only reinterprets scalars and vectors of equal size.
INVALID_AS_TYPE = re.compile(r"as_type<\s*(bool|array|metal::array)\b")

def needs_metal_guard(src):
    """Whether Slang's Metal output of the shader has an as_type Apple's compiler rejects."""
    with tempfile.TemporaryDirectory() as d:
        p = os.path.join(d, "s.slang")
        open(p, "w").write(src)
        o = os.path.join(d, "s.metal")
        subprocess.run(["slangc", p, "-I", os.path.join(_root, "shaders"), "-target", "metal", "-entry", "computeMain",
                        "-stage", "compute", "-warnings-disable", "39029", "-o", o], check=True, capture_output=True)
        return INVALID_AS_TYPE.search(open(o).read()) is not None

table = []
known_files = []
for name, fields in groups:
    T, lv, cbSize, sbSize, pushFits, aggregate, src, known = gen_group(name, fields)
    if needs_metal_guard(src):
        print(f"{name}: Load<T>/Store<T> left out on Metal (invalid as_type)")
        T, lv, cbSize, sbSize, pushFits, aggregate, src, known = gen_group(name, fields, metalGuard=True)
        assert not needs_metal_guard(src)
    check_reflection(T, name, src)
    open(os.path.join(OUT_SHADERS, f"Layout{name}.slang"), "w").write(src)
    if known:
        fn = f"LayoutKnownFailure{name}.slang"
        open(os.path.join(OUT_KNOWN, fn), "w").write(known)
        known_files.append(fn)
    table.append((name, lv, cbSize, sbSize, pushFits, aggregate))

with open(OUT_TABLE, "w") as f:
    f.write("""#pragma once

// Generated by tests/backend/GenerateBufferLayoutTests.py: every leaf of each type
// group in tests/shaders/Layout*.slang, with its byte offset under D3D12's
// constant buffer packing and under packed structured layout (ADR 0034).

#include <cstdint>

namespace layout {

enum class Kind : uint8_t
{
    Float,
    Int,
    Uint,
    Bool,
};

struct Leaf
{
    const char* name;
    Kind kind;
    uint32_t constantOffset;
    uint32_t structuredOffset;
};

struct Group
{
    const char* name;
    const Leaf* leaves;
    uint32_t leafCount;
    uint32_t constantSize;   // bytes under constant buffer packing
    uint32_t structuredSize; // the structured stride
    bool fitsPushConstants;
    bool hasAggregates;      // arrays or structs: no whole copy from a heap constant buffer
};

""")
    for name, lv, cbSize, sbSize, pushFits, aggregate in table:
        f.write(f"inline constexpr Leaf {name[0].lower() + name[1:]}Leaves[] = {{\n")
        for e, k, cb, sb in lv:
            f.write(f'    {{"{e.lstrip(".")}", Kind::{k.capitalize()}, {cb}, {sb}}},\n')
        f.write("};\n\n")
    f.write("inline constexpr Group groups[] = {\n")
    for name, lv, cbSize, sbSize, pushFits, aggregate in table:
        v = name[0].lower() + name[1:] + "Leaves"
        f.write(f'    {{"{name}", {v}, {len(lv)}, {cbSize}, {sbSize}, {str(pushFits).lower()}, {str(aggregate).lower()}}},\n')
    f.write("};\n\n} // namespace layout\n")

# A scalar packed into the unused end of a row_major matrix's last row:
# HLSL allows it; SPIR-V's layout rules count the full row, so the members
# overlap and spirv-val rejects the module (ADR 0034).
open(os.path.join(OUT_KNOWN, "LayoutKnownFailureDxcArrays.slang"), "w").write("""// Generated by tests/backend/GenerateBufferLayoutTests.py.
// ByteAddressBuffer Load<T> and Store<T> of this struct crash DXC
// 1.9.2609.5 (an internal compiler error, access violation) compiling Slang's
// HLSL; dropping any one member avoids it (ADR 0034). A CTest test on D3D12
// builds expects the crash.

struct DxcArrays
{
    float a[3];
    float2 b[2];
    float c;
    float3 d[2];
    float3x3 e[2];
};

struct PushConstants
{
    uint src;
    uint out;
};

[[vk::push_constant]] ConstantBuffer<PushConstants> g_push;

[numthreads(1, 1, 1)]
void main(uint3 id : SV_DispatchThreadID)
{
    ByteAddressBuffer raw = ResourceDescriptorHeap[g_push.src];
    RWByteAddressBuffer out = ResourceDescriptorHeap[g_push.out];
    out.Store<DxcArrays>(16, raw.Load<DxcArrays>(16));
}
""")
known_files.append("LayoutKnownFailureDxcArrays.slang")

fn = "LayoutKnownFailureRowMajorPacking.slang"
open(os.path.join(OUT_KNOWN, fn), "w").write("""// Generated by tests/backend/GenerateBufferLayoutTests.py.
// A float packed after a row_major float3x3 in the root constant
// buffer. HLSL packs it into the matrix's last 16-byte register; SPIR-V's
// layout rules count that register whole, so spirv-val reports overlapping
// members (ADR 0034). A CTest test expects the failure.

struct RowMajorPacking
{
    row_major float3x3 m;
    float x;
};

struct PushConstants
{
    uint out;
};

[[vk::push_constant]] ConstantBuffer<PushConstants> g_push;
ConstantBuffer<RowMajorPacking> g_root : register(b1);

[numthreads(1, 1, 1)]
void main(uint3 id : SV_DispatchThreadID)
{
    RWStructuredBuffer<float> out = ResourceDescriptorHeap[g_push.out];
    out[0] = g_root.m[2][2] + g_root.x;
}
""")
known_files.append(fn)

for name, lv, cbSize, sbSize, pushFits, aggregate in table:
    print(f"{name:16} leaves {len(lv):3}  cb {cbSize:4}  sb {sbSize:4}  push {pushFits}  aggregate {aggregate}")
print("known failures:", known_files)
if shutil.which("clang-format"):
    subprocess.run(["clang-format", "-i", OUT_TABLE], check=True)
