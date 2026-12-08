// Heap writes (ADRs 0031, 0073, 0074). Each heap entry is 8 bytes that
// slag.slang reads: a buffer's GPU address, or the MTLResourceID of a texture
// view or sampler.

#include "common/Formats.h"
#include "common/Logging.h"
#include "metal/MetalBackend.h"

#include <cstring>

namespace slag::metal {

namespace {

uint64_t toEntry(MTLResourceID id)
{
    uint64_t entry = 0;
    static_assert(sizeof(id) == sizeof(entry), "a heap entry holds one MTLResourceID");
    std::memcpy(&entry, &id, sizeof(entry));
    return entry;
}

MTLTextureType viewType(TextureViewType type)
{
    switch (type)
    {
    case TextureViewType::Texture1D:
        return MTLTextureType1D;
    case TextureViewType::Texture1DArray:
        return MTLTextureType1DArray;
    case TextureViewType::Texture2D:
        return MTLTextureType2D;
    case TextureViewType::Texture2DArray:
        return MTLTextureType2DArray;
    case TextureViewType::Texture2DMS:
        return MTLTextureType2DMultisample;
    case TextureViewType::Texture2DMSArray:
        return MTLTextureType2DMultisampleArray;
    case TextureViewType::Texture3D:
        return MTLTextureType3D;
    case TextureViewType::TextureCube:
        return MTLTextureTypeCube;
    case TextureViewType::TextureCubeArray:
        return MTLTextureTypeCubeArray;
    }
    return MTLTextureType2D;
}

MTLSamplerMinMagFilter toFilter(Filter filter)
{
    return filter == Filter::Linear ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest;
}

MTLSamplerAddressMode toAddressMode(AddressMode mode)
{
    switch (mode)
    {
    case AddressMode::Wrap:
        return MTLSamplerAddressModeRepeat;
    case AddressMode::Mirror:
        return MTLSamplerAddressModeMirrorRepeat;
    case AddressMode::Clamp:
        return MTLSamplerAddressModeClampToEdge;
    case AddressMode::Border:
        return MTLSamplerAddressModeClampToBorderColor;
    case AddressMode::MirrorOnce:
        return MTLSamplerAddressModeMirrorClampToEdge;
    }
    return MTLSamplerAddressModeRepeat;
}

MTLSamplerBorderColor toBorderColor(BorderColor color)
{
    switch (color)
    {
    case BorderColor::TransparentBlack:
        return MTLSamplerBorderColorTransparentBlack;
    case BorderColor::OpaqueBlack:
        return MTLSamplerBorderColorOpaqueBlack;
    case BorderColor::OpaqueWhite:
        return MTLSamplerBorderColorOpaqueWhite;
    }
    return MTLSamplerBorderColorTransparentBlack;
}

// Buffer<T> / RWBuffer<T>: a texture buffer view of the range.
void writeTypedBuffer(GraphicsDeviceImpl& device, uint32_t index, const BufferDescriptorInfo& info)
{
    auto* buffer = static_cast<BufferImpl*>(info.buffer);
    MTLTextureUsage usage = MTLTextureUsageShaderRead;
    if (info.kind == BufferDescriptorKind::RWTyped)
    {
        usage |= MTLTextureUsageShaderWrite;
    }
    MTLTextureDescriptor* descriptor =
        [MTLTextureDescriptor textureBufferDescriptorWithPixelFormat:toMTLPixelFormat(info.format)
                                                               width:info.count
                                                     resourceOptions:resourceOptions(buffer->kind)
                                                               usage:usage];
    MTLResourceID id =
        [device.viewPool setTextureViewFromBuffer:buffer->buffer
                                       descriptor:descriptor
                                           offset:info.offset
                                      bytesPerRow:uint64_t(info.count) * formatInfo(info.format).blockBytes
                                          atIndex:index];
    static_cast<uint64_t*>(device.resourceHeap.contents)[index] = toEntry(id);
}

} // namespace

void writeBufferDescriptor(GraphicsDeviceCommon* common, uint32_t index, const BufferDescriptorInfo& info)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    auto* entries = static_cast<uint64_t*>(device.resourceHeap.contents);
    switch (info.kind)
    {
    case BufferDescriptorKind::Constant:
    case BufferDescriptorKind::Raw:
    case BufferDescriptorKind::Structured:
    case BufferDescriptorKind::RWRaw:
    case BufferDescriptorKind::RWStructured:
        // A bare address: the shader's type gives the layout; the size isn't
        // kept, so there are no bounds (ADR 0073).
        entries[index] = info.address;
        return;
    case BufferDescriptorKind::Typed:
    case BufferDescriptorKind::RWTyped:
        @autoreleasepool
        {
            writeTypedBuffer(device, index, info);
        }
        return;
    }
}

void writeTextureDescriptor(GraphicsDeviceCommon* common, uint32_t index, const TextureDescriptorInfo& info)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    auto* texture = static_cast<TextureImpl*>(info.texture);
    @autoreleasepool
    {
        MTLTextureViewDescriptor* view = [MTLTextureViewDescriptor new];
        // The stencil plane reads through a stencil view; the depth plane
        // through the depth format itself.
        view.pixelFormat = hasTraits(texture->format, FormatTraits::Stencil) && info.plane == TexturePlane::Stencil
                               ? MTLPixelFormatX32_Stencil8
                               : toMTLPixelFormat(info.format);
        view.textureType = viewType(info.viewType);
        view.levelRange = NSMakeRange(info.baseMip, info.mipCount);
        // Metal counts cube slices in faces, as Slag counts layers. 3D
        // textures have one slice.
        view.sliceRange = info.viewType == TextureViewType::Texture3D ? NSMakeRange(0, 1)
                                                                      : NSMakeRange(info.baseLayer, info.layerCount);
        MTLResourceID id = [device.viewPool setTextureView:texture->texture descriptor:view atIndex:index];
        static_cast<uint64_t*>(device.resourceHeap.contents)[index] = toEntry(id);
    }
}

void writeSamplerDescriptor(GraphicsDeviceCommon* common, uint32_t index, const SamplerDescriptor& descriptor)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    @autoreleasepool
    {
        MTLSamplerDescriptor* sampler = [MTLSamplerDescriptor new];
        sampler.minFilter = toFilter(descriptor.minFilter);
        sampler.magFilter = toFilter(descriptor.magFilter);
        sampler.mipFilter =
            descriptor.mipFilter == Filter::Linear ? MTLSamplerMipFilterLinear : MTLSamplerMipFilterNearest;
        sampler.sAddressMode = toAddressMode(descriptor.addressU);
        sampler.tAddressMode = toAddressMode(descriptor.addressV);
        sampler.rAddressMode = toAddressMode(descriptor.addressW);
        sampler.maxAnisotropy = descriptor.maxAnisotropy;
        sampler.compareFunction =
            descriptor.compareEnable ? toMTLCompareFunction(descriptor.compareOp) : MTLCompareFunctionNever;
        sampler.lodMinClamp = descriptor.minLod;
        sampler.lodMaxClamp = descriptor.maxLod;
        sampler.borderColor = toBorderColor(descriptor.borderColor);
        sampler.supportArgumentBuffers = YES; // referenced by gpuResourceID from the heap
        // Apple10 only, behind the samplerLodBias and samplerReduction
        // capabilities; the defaults need no setting.
        if (descriptor.mipLodBias != 0.0f)
        {
            sampler.lodBias = descriptor.mipLodBias;
        }
        if (descriptor.reductionMode != ReductionMode::Standard)
        {
            sampler.reductionMode = descriptor.reductionMode == ReductionMode::Minimum ? MTLSamplerReductionModeMinimum
                                                                                       : MTLSamplerReductionModeMaximum;
        }
        id<MTLSamplerState> state = [device.device newSamplerStateWithDescriptor:sampler];
        if (!state)
        {
            // Metal limits unique sampler descriptions per app (996 on
            // Apple7/8); identical ones share a sampler (ADR 0074).
            logMessage(messageSink(device.instance), MessageSeverity::Error, MessageSource::Slag,
                       "slag: GraphicsDevice::writeSampler: Metal couldn't create the sampler for slot %u (this GPU "
                       "allows %llu unique samplers); the slot is unchanged",
                       index, static_cast<unsigned long long>(device.device.maxArgumentBufferSamplerCount));
            return;
        }
        static_cast<uint64_t*>(device.samplerHeap.contents)[index] = toEntry(state.gpuResourceID);
        void*& slot = device.samplers[index];
        if (slot)
        {
            CFRelease(slot);
        }
        slot = (__bridge_retained void*)state;
    }
}

} // namespace slag::metal
