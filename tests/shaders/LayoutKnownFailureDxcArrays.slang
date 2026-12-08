// Generated: ByteAddressBuffer Load<T> and Store<T> of this struct crash DXC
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
