// Reads matrices from a constant buffer in the resource heap and from the
// root constant buffer (register b1), whole and one row at a time, writing
// their rows and a product to an output buffer. Used by DescriptorTests.cpp.
// Guards against shader-slang/slang#14541: heap constant buffer matrices read
// wrong on NVIDIA Vulkan.

import slag;

struct PushConstants
{
    uint constants;
    uint output;
};

[[vk::push_constant]] ConstantBuffer<PushConstants> g_push;

struct Matrices
{
    float4x4 square;
    float3x4 wide; // 3 rows, 4 columns
};

ConstantBuffer<Matrices> g_root : register(b1);

[numthreads(1, 1, 1)]
void computeMain(uint3 id : SV_DispatchThreadID)
{
    ConstantBuffer<Matrices> heap = heapResource<ConstantBuffer<Matrices>>(g_push.constants);
    RWStructuredBuffer<float4> output = heapResource<RWStructuredBuffer<float4>>(g_push.output);
    const float4 v = float4(1.0, 2.0, 3.0, 4.0);

    float4x4 square = heap.square;
    float3x4 wide = heap.wide;
    for (int r = 0; r < 4; ++r)
    {
        output[r] = square[r];
    }
    output[4] = mul(square, v);
    for (int r = 0; r < 3; ++r)
    {
        output[5 + r] = wide[r];
    }

    float4x4 root = g_root.square;
    for (int r = 0; r < 4; ++r)
    {
        output[8 + r] = root[r];
    }
    output[12] = mul(root, v);

    // One row at a time, without loading the whole matrix.
    for (int r = 0; r < 4; ++r)
    {
        output[13 + r] = heap.square[r];
        output[20 + r] = g_root.square[r];
    }
    for (int r = 0; r < 3; ++r)
    {
        output[17 + r] = heap.wide[r];
    }
}
