// Generated: copies Arrays whole out of a heap constant buffer. Slang
// 2026.18.2 emits invalid SPIR-V for it (ADR 0034); a CTest test expects the
// compile or spirv-val to fail, so a fixed Slang shows up as that test failing.

struct Arrays
{
    float a[3];
    float2 b[2];
    float c;
    float3 d[2];
    uint f[2];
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
    ConstantBuffer<Arrays> heap = ResourceDescriptorHeap[g_push.src];
    RWStructuredBuffer<Arrays> out = ResourceDescriptorHeap[g_push.out];
    out[0] = heap;
}
