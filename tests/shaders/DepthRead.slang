// Paints the depth it reads from the depth attachment it is tested against.
// Used by RenderTests.cpp for depth that is an attachment and a shader
// resource at once (ADR 0049).

import slag;

[[vk::push_constant]] ConstantBuffer<uint> g_depthSlot;

[shader("fragment")]
float4 pixelMain(float4 position : SV_Position) : SV_Target
{
    Texture2D<float> depth = heapResource<Texture2D<float>>(g_depthSlot);
    return float4(depth.Load(int3(int2(position.xy), 0)), 0.0, 0.0, 1.0);
}
