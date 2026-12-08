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

} // namespace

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
