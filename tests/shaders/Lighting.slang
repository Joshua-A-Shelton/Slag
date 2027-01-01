// Breaks each part of ADR 0034's rule for structs that read the same on
// Metal, so cmake/SlagLayoutCheck.cmake must reject it (LayoutCheckTest.cmake).

import slag;

struct LightingConstants
{
    float4 color;
    float3 direction;
    float radius;
    float weights[3];
    float2x2 rotation;
    bool enabled;
};

ConstantBuffer<LightingConstants> g_root : register(b1);

[shader("pixel")]
float4 pixelMain() : SV_Target
{
    float weight = g_root.weights[1] * g_root.rotation[0][1] * g_root.radius;
    return g_root.enabled ? g_root.color * weight : float4(g_root.direction, 1);
}
