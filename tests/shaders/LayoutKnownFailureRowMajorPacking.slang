// Generated: a float packed after a row_major float3x3 in the root constant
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
