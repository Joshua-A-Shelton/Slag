// Generated: copies ArraysInStructs whole out of a heap constant buffer. Slang
// 2026.18.2 emits invalid SPIR-V for it (ADR 0034); a CTest test expects the
// compile or spirv-val to fail, so a fixed Slang shows up as that test failing.

struct WithArray
{
    float a[2];
    float3 b;
};
struct ArraysInStructs
{
    WithArray w;
    float y;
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
    ConstantBuffer<ArraysInStructs> heap = ResourceDescriptorHeap[g_push.src];
    RWStructuredBuffer<ArraysInStructs> out = ResourceDescriptorHeap[g_push.out];
    out[0] = heap;
}
