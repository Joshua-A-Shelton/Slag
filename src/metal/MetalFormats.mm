// PixelFormat to Metal pixel and vertex formats (ADRs 0022, 0038, 0074).

#include "common/Formats.h"
#include "metal/MetalBackend.h"

namespace slag::metal {

namespace {

// Indexed by PixelFormat; Invalid where Metal has no such texture format
// (the vertex-only 3-component formats).
constexpr MTLPixelFormat pixelFormats[] = {
    MTLPixelFormatInvalid,

    MTLPixelFormatR8Unorm,         MTLPixelFormatR8Snorm,       MTLPixelFormatR8Uint,
    MTLPixelFormatR8Sint,          MTLPixelFormatRG8Unorm,      MTLPixelFormatRG8Snorm,
    MTLPixelFormatRG8Uint,         MTLPixelFormatRG8Sint,       MTLPixelFormatRGBA8Unorm,
    MTLPixelFormatRGBA8Unorm_sRGB, MTLPixelFormatRGBA8Snorm,    MTLPixelFormatRGBA8Uint,
    MTLPixelFormatRGBA8Sint,       MTLPixelFormatBGRA8Unorm,    MTLPixelFormatBGRA8Unorm_sRGB,

    MTLPixelFormatR16Unorm,        MTLPixelFormatR16Snorm,      MTLPixelFormatR16Uint,
    MTLPixelFormatR16Sint,         MTLPixelFormatR16Float,      MTLPixelFormatRG16Unorm,
    MTLPixelFormatRG16Snorm,       MTLPixelFormatRG16Uint,      MTLPixelFormatRG16Sint,
    MTLPixelFormatRG16Float,       MTLPixelFormatRGBA16Unorm,   MTLPixelFormatRGBA16Snorm,
    MTLPixelFormatRGBA16Uint,      MTLPixelFormatRGBA16Sint,    MTLPixelFormatRGBA16Float,

    MTLPixelFormatR32Uint,         MTLPixelFormatR32Sint,       MTLPixelFormatR32Float,
    MTLPixelFormatRG32Uint,        MTLPixelFormatRG32Sint,      MTLPixelFormatRG32Float,
    MTLPixelFormatInvalid, // R32G32B32Uint: vertex attributes only
    MTLPixelFormatInvalid, // R32G32B32Sint
    MTLPixelFormatInvalid, // R32G32B32Float
    MTLPixelFormatRGBA32Uint,      MTLPixelFormatRGBA32Sint,    MTLPixelFormatRGBA32Float,

    MTLPixelFormatRGB10A2Unorm,    MTLPixelFormatRGB10A2Uint,   MTLPixelFormatRG11B10Float,
    MTLPixelFormatRGB9E5Float,

    MTLPixelFormatDepth16Unorm,    MTLPixelFormatDepth32Float,  MTLPixelFormatDepth32Float_Stencil8,

    MTLPixelFormatBC1_RGBA,        MTLPixelFormatBC1_RGBA_sRGB, MTLPixelFormatBC3_RGBA,
    MTLPixelFormatBC3_RGBA_sRGB,   MTLPixelFormatBC4_RUnorm,    MTLPixelFormatBC4_RSnorm,
    MTLPixelFormatBC5_RGUnorm,     MTLPixelFormatBC5_RGSnorm,   MTLPixelFormatBC6H_RGBUfloat,
    MTLPixelFormatBC6H_RGBFloat,   MTLPixelFormatBC7_RGBAUnorm, MTLPixelFormatBC7_RGBAUnorm_sRGB,
};
static_assert(sizeof(pixelFormats) / sizeof(pixelFormats[0]) == pixelFormatCount, "one entry per PixelFormat");

// Indexed by PixelFormat; Invalid where Metal has no such vertex format.
constexpr MTLVertexFormat vertexFormats[] = {
    MTLVertexFormatInvalid,

    MTLVertexFormatUCharNormalized,
    MTLVertexFormatCharNormalized,
    MTLVertexFormatUChar,
    MTLVertexFormatChar,
    MTLVertexFormatUChar2Normalized,
    MTLVertexFormatChar2Normalized,
    MTLVertexFormatUChar2,
    MTLVertexFormatChar2,
    MTLVertexFormatUChar4Normalized,
    MTLVertexFormatInvalid, // R8G8B8A8UnormSrgb
    MTLVertexFormatChar4Normalized,
    MTLVertexFormatUChar4,
    MTLVertexFormatChar4,
    MTLVertexFormatUChar4Normalized_BGRA,
    MTLVertexFormatInvalid, // B8G8R8A8UnormSrgb

    MTLVertexFormatUShortNormalized,
    MTLVertexFormatShortNormalized,
    MTLVertexFormatUShort,
    MTLVertexFormatShort,
    MTLVertexFormatHalf,
    MTLVertexFormatUShort2Normalized,
    MTLVertexFormatShort2Normalized,
    MTLVertexFormatUShort2,
    MTLVertexFormatShort2,
    MTLVertexFormatHalf2,
    MTLVertexFormatUShort4Normalized,
    MTLVertexFormatShort4Normalized,
    MTLVertexFormatUShort4,
    MTLVertexFormatShort4,
    MTLVertexFormatHalf4,

    MTLVertexFormatUInt,
    MTLVertexFormatInt,
    MTLVertexFormatFloat,
    MTLVertexFormatUInt2,
    MTLVertexFormatInt2,
    MTLVertexFormatFloat2,
    MTLVertexFormatUInt3,
    MTLVertexFormatInt3,
    MTLVertexFormatFloat3,
    MTLVertexFormatUInt4,
    MTLVertexFormatInt4,
    MTLVertexFormatFloat4,

    MTLVertexFormatUInt1010102Normalized,
    MTLVertexFormatInvalid, // R10G10B10A2Uint
    MTLVertexFormatFloatRG11B10,
    MTLVertexFormatInvalid, // R9G9B9E5SharedExp: sampling only

    MTLVertexFormatInvalid, // depth/stencil and block-compressed formats
    MTLVertexFormatInvalid,
    MTLVertexFormatInvalid,
    MTLVertexFormatInvalid,
    MTLVertexFormatInvalid,
    MTLVertexFormatInvalid,
    MTLVertexFormatInvalid,
    MTLVertexFormatInvalid,
    MTLVertexFormatInvalid,
    MTLVertexFormatInvalid,
    MTLVertexFormatInvalid,
    MTLVertexFormatInvalid,
    MTLVertexFormatInvalid,
    MTLVertexFormatInvalid,
    MTLVertexFormatInvalid,
};
static_assert(sizeof(vertexFormats) / sizeof(vertexFormats[0]) == pixelFormatCount, "one entry per PixelFormat");

// What the Apple7 family (every Metal 4 GPU) supports per format, from
// Apple's Metal feature set tables; queryFormatSupport adds what varies by
// device. Multisample4 marks the formats that have MSAA at all.
constexpr FormatSupport S = FormatSupport::Sampled;
constexpr FormatSupport F = FormatSupport::LinearFilter;
constexpr FormatSupport R = FormatSupport::RenderTarget;
constexpr FormatSupport B = FormatSupport::Blend;
constexpr FormatSupport M = FormatSupport::Multisample4;
constexpr FormatSupport W = FormatSupport::ShaderWrite;
constexpr FormatSupport A = FormatSupport::Atomics;
constexpr FormatSupport D = FormatSupport::DepthStencil;
constexpr FormatSupport T = FormatSupport::TypedBuffer;   // texture buffer read
constexpr FormatSupport U = FormatSupport::RWTypedBuffer; // texture buffer write
// ShaderWriteLoad: read_write textures, on read-write tier 2 devices. The
// same formats have read_write texture buffers.
constexpr FormatSupport L = FormatSupport::ShaderWriteLoad;
constexpr FormatSupport N = FormatSupport::None;

constexpr FormatSupport apple7Support[] = {
    N,

    S | F | R | B | M | W | L | T | U, // R8Unorm
    S | F | R | B | M | W | T | U,     // R8Snorm
    S | R | M | W | L | T | U,         // R8Uint
    S | R | M | W | L | T | U,         // R8Sint
    S | F | R | B | M | W | T | U,     // R8G8Unorm
    S | F | R | B | M | W | T | U,     // R8G8Snorm
    S | R | M | W | T | U,             // R8G8Uint
    S | R | M | W | T | U,             // R8G8Sint
    S | F | R | B | M | W | L | T | U, // R8G8B8A8Unorm
    S | F | R | B | M,                 // R8G8B8A8UnormSrgb
    S | F | R | B | M | W | T | U,     // R8G8B8A8Snorm
    S | R | M | W | L | T | U,         // R8G8B8A8Uint
    S | R | M | W | L | T | U,         // R8G8B8A8Sint
    S | F | R | B | M | W | T,         // B8G8R8A8Unorm: texture buffers read only
    S | F | R | B | M,                 // B8G8R8A8UnormSrgb

    S | F | R | B | M | W | T | U,     // R16Unorm
    S | F | R | B | M | W | T | U,     // R16Snorm
    S | R | M | W | L | T | U,         // R16Uint
    S | R | M | W | L | T | U,         // R16Sint
    S | F | R | B | M | W | L | T | U, // R16Float
    S | F | R | B | M | W | T | U,     // R16G16Unorm
    S | F | R | B | M | W | T | U,     // R16G16Snorm
    S | R | M | W | T | U,             // R16G16Uint
    S | R | M | W | T | U,             // R16G16Sint
    S | F | R | B | M | W | T | U,     // R16G16Float
    S | F | R | B | M | W | T | U,     // R16G16B16A16Unorm
    S | F | R | B | M | W | T | U,     // R16G16B16A16Snorm
    S | R | M | W | L | T | U,         // R16G16B16A16Uint
    S | R | M | W | L | T | U,         // R16G16B16A16Sint
    S | F | R | B | M | W | L | T | U, // R16G16B16A16Float

    // 32-bit float filtering depends on the device.
    S | R | M | W | L | A | T | U, // R32Uint
    S | R | M | W | L | A | T | U, // R32Sint
    S | R | B | M | W | L | T | U, // R32Float
    S | R | M | W | T | U,         // R32G32Uint
    S | R | M | W | T | U,         // R32G32Sint
    S | R | B | M | W | T | U,     // R32G32Float
    N,                             // R32G32B32Uint: vertex attributes only
    N,                             // R32G32B32Sint
    N,                             // R32G32B32Float
    S | R | M | W | L | T | U,     // R32G32B32A32Uint
    S | R | M | W | L | T | U,     // R32G32B32A32Sint
    S | R | B | M | W | L | T | U, // R32G32B32A32Float

    S | F | R | B | M | W | T | U, // R10G10B10A2Unorm
    S | R | M | W | T | U,         // R10G10B10A2Uint
    S | F | R | B | M | W | T | U, // R11G11B10Float
    S | F | R | B | M | W,         // R9G9B9E5SharedExp (Slag allows sampling only)

    S | F | M | D, // D16Unorm
    S | M | D,     // D32Float: filtering from Apple9
    S | M | D,     // D32FloatS8Uint

    S | F,
    S | F,
    S | F,
    S | F,
    S | F,
    S | F, // BC1 to BC5: if the device has BC
    S | F,
    S | F,
    S | F,
    S | F,
    S | F,
    S | F, // BC5 to BC7
};
static_assert(sizeof(apple7Support) / sizeof(apple7Support[0]) == pixelFormatCount, "one entry per PixelFormat");

} // namespace

void queryFormatSupport(id<MTLDevice> device, FormatSupport* support)
{
    bool floatFiltering = device.supports32BitFloatFiltering;
    bool apple9 = [device supportsFamily:MTLGPUFamilyApple9];
    bool readWriteTier2 = device.readWriteTextureSupport == MTLReadWriteTextureTier2;
    FormatSupport msaa = FormatSupport::None;
    msaa |= [device supportsTextureSampleCount:2] ? FormatSupport::Multisample2 : FormatSupport::None;
    msaa |= [device supportsTextureSampleCount:4] ? FormatSupport::Multisample4 : FormatSupport::None;
    msaa |= [device supportsTextureSampleCount:8] ? FormatSupport::Multisample8 : FormatSupport::None;
    for (size_t index = 0; index < pixelFormatCount; ++index)
    {
        auto format = static_cast<PixelFormat>(index);
        const FormatInfo& info = formatInfo(format);
        FormatSupport value = apple7Support[index];
        if ((value & M) != N)
        {
            value = (value & ~M) | msaa;
        }
        if (!readWriteTier2)
        {
            value &= ~L;
        }
        bool float32 = format == PixelFormat::R32Float || format == PixelFormat::R32G32Float ||
                       format == PixelFormat::R32G32B32A32Float;
        if (float32 && floatFiltering)
        {
            value |= F;
        }
        if ((format == PixelFormat::D32Float || format == PixelFormat::D32FloatS8Uint) && apple9)
        {
            value |= F;
        }
        if ((info.traits & FormatTraits::Compressed) != FormatTraits::None && !device.supportsBCTextureCompression)
        {
            value = N;
        }
        if (vertexFormats[index] != MTLVertexFormatInvalid)
        {
            value |= FormatSupport::VertexBuffer;
        }
        // Never more than Slag exposes (the "—" entries).
        support[index] = value & info.allowed;
    }
}

MTLPixelFormat toMTLPixelFormat(PixelFormat format)
{
    size_t index = static_cast<size_t>(format);
    return index < pixelFormatCount ? pixelFormats[index] : MTLPixelFormatInvalid;
}

MTLVertexFormat toMTLVertexFormat(PixelFormat format)
{
    size_t index = static_cast<size_t>(format);
    return index < pixelFormatCount ? vertexFormats[index] : MTLVertexFormatInvalid;
}

} // namespace slag::metal
