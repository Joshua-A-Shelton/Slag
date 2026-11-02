// Discards the left half of a 32-pixel-wide target and paints the rest
// white. Used by RenderTests.cpp to check that discard works as in D3D12
// (ADR 0034).

[shader("fragment")]
float4 pixelMain(float4 position : SV_Position) : SV_Target
{
    if (position.x < 16.0)
    {
        discard;
    }
    return float4(1.0, 1.0, 1.0, 1.0);
}
