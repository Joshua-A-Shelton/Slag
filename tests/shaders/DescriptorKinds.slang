// Reads one value through every descriptor kind and writes them to an output
// buffer; writes one texel of a RWTexture2D. Used by DescriptorTests.cpp.

import slag;

struct PushConstants
{
    uint constants;
    uint raw;
    uint structured;
    uint typed;
    uint texture;
    uint sampler;
    uint rwTexture;
    uint output;
};

[[vk::push_constant]] ConstantBuffer<PushConstants> g_push;

struct Constants
{
    float4 value;
};

[numthreads(1, 1, 1)]
void computeMain(uint3 id : SV_DispatchThreadID)
{
    RWStructuredBuffer<float4> output = heapResource<RWStructuredBuffer<float4>>(g_push.output);
    ConstantBuffer<Constants> constants = heapResource<ConstantBuffer<Constants>>(g_push.constants);
    ByteAddressBuffer raw = heapResource<ByteAddressBuffer>(g_push.raw);
    StructuredBuffer<float4> structured = heapResource<StructuredBuffer<float4>>(g_push.structured);
    Buffer<float4> typed = heapResource<Buffer<float4>>(g_push.typed);
    Texture2D<float4> texture = heapResource<Texture2D<float4>>(g_push.texture);
    SamplerState sampler = heapSampler<SamplerState>(g_push.sampler);
    RWTexture2D<float4> rwTexture = heapResource<RWTexture2D<float4>>(g_push.rwTexture);

    output[0] = constants.value;
    output[1] = asfloat(raw.Load4(16));
    output[2] = structured[1];
    output[3] = typed[2];
    output[4] = texture.SampleLevel(sampler, float2(2.5 / 4.0, 1.5 / 4.0), 0); // texel (2, 1), point sampled
    output[5] = texture.Load(int3(3, 2, 0));
    rwTexture[int2(1, 1)] = float4(1.0, 0.0, 1.0, 1.0);
}
