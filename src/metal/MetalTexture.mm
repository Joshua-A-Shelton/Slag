// Textures and attachment views (ADRs 0021, 0022, 0035, 0074). Textures are
// private storage, placed in a block's heap or in their own allocation.

#include "common/Formats.h"
#include "metal/MetalBackend.h"

namespace slag::metal {

namespace {

// D3D12's texture placement alignments, as on the other backends (ADR 0023).
constexpr uint64_t smallTextureAlignment = 4096;
constexpr uint64_t textureAlignment = 65536;
constexpr uint64_t msaaAlignment = 4u << 20;

uint64_t alignUp(uint64_t value, uint64_t alignment)
{
    return (value + alignment - 1) / alignment * alignment;
}

bool hasUsage(TextureUsage usage, TextureUsage flag)
{
    return (usage & flag) != TextureUsage::None;
}

MTLTextureType textureType(const TextureCreateInfo& info)
{
    bool multisample = info.sampleCount > 1;
    switch (info.type)
    {
    case TextureType::Texture1D:
        return MTLTextureType1D;
    case TextureType::Texture1DArray:
        return MTLTextureType1DArray;
    case TextureType::Texture2D:
        return multisample ? MTLTextureType2DMultisample : MTLTextureType2D;
    case TextureType::Texture2DArray:
        return multisample ? MTLTextureType2DMultisampleArray : MTLTextureType2DArray;
    case TextureType::Texture3D:
        return MTLTextureType3D;
    case TextureType::TextureCube:
        return MTLTextureTypeCube;
    case TextureType::TextureCubeArray:
        return MTLTextureTypeCubeArray;
    }
    return MTLTextureType2D;
}

MTLTextureDescriptor* textureDescriptor(const GraphicsDeviceImpl& device, const TextureCreateInfo& info)
{
    MTLTextureDescriptor* descriptor = [MTLTextureDescriptor new];
    descriptor.textureType = textureType(info);
    descriptor.pixelFormat = toMTLPixelFormat(info.format);
    descriptor.width = info.width;
    descriptor.height = info.height;
    descriptor.depth = info.type == TextureType::Texture3D ? info.depth : 1;
    descriptor.mipmapLevelCount = info.mipCount;
    descriptor.sampleCount = info.sampleCount;
    bool cube = info.type == TextureType::TextureCube || info.type == TextureType::TextureCubeArray;
    descriptor.arrayLength = cube ? info.layerCount / 6 : info.layerCount;
    // Textures live in GpuOnly memory (ADR 0021); placed ones must match
    // their heap's options.
    descriptor.resourceOptions = resourceOptions(MemoryKind::GpuOnly);

    MTLTextureUsage usage = MTLTextureUsageShaderRead;
    if (hasUsage(info.usage, TextureUsage::RenderTarget | TextureUsage::DepthStencil))
    {
        usage |= MTLTextureUsageRenderTarget;
    }
    if (hasUsage(info.usage, TextureUsage::ShaderWrite))
    {
        usage |= MTLTextureUsageShaderWrite;
        if ((device.formatSupport[static_cast<size_t>(info.format)] & FormatSupport::Atomics) != FormatSupport::None)
        {
            usage |= MTLTextureUsageShaderAtomic;
        }
    }
    // Views in another format (castable formats, ADR 0022), and stencil
    // views of a depth/stencil texture, need PixelFormatView.
    if (!info.castableFormats.empty() || hasTraits(info.format, FormatTraits::Stencil))
    {
        usage |= MTLTextureUsagePixelFormatView;
    }
    descriptor.usage = usage;
    return descriptor;
}

} // namespace

Result<TextureCommon*> createTexture(GraphicsDeviceCommon* common, const TextureCreateInfo& info)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    auto* texture = device.instance->allocator.create<TextureImpl>();
    if (!texture)
    {
        return Status::OutOfHostMemory;
    }
    texture->device = &device;
    texture->functions = device.functions;
    auto* block = static_cast<MemoryBlockImpl*>(info.placement.memoryBlock);
    @autoreleasepool
    {
        MTLTextureDescriptor* descriptor = textureDescriptor(device, info);
        texture->texture = block ? [block->heap newTextureWithDescriptor:descriptor offset:info.placement.offset]
                                 : [device.device newTextureWithDescriptor:descriptor];
        if (!texture->texture)
        {
            device.instance->allocator.destroy(texture);
            return Status::OutOfDeviceMemory;
        }
        texture->texture.label = toNSString(info.debugName);
    }
    if (!block)
    {
        addResidency(device, texture->texture); // placed textures are resident with their heap
    }
    return static_cast<TextureCommon*>(texture);
}

void destroyTexture(GraphicsDeviceCommon* common, TextureCommon* object)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    auto* texture = static_cast<TextureImpl*>(object);
    if (!texture->texture.heap)
    {
        removeResidency(device, texture->texture); // its own allocation
    }
    texture->texture = nil;
    destroyObject(device.instance, texture);
}

PlacementInfo texturePlacementInfo(const GraphicsDeviceCommon* common, const TextureCreateInfo& info)
{
    auto& device = *static_cast<const GraphicsDeviceImpl*>(common);
    MTLSizeAndAlign required = {};
    @autoreleasepool
    {
        required = [device.device heapTextureSizeAndAlignWithDescriptor:textureDescriptor(device, info)];
    }
    // Like D3D12: 4 KB for small textures that aren't targets, 4 MB for MSAA,
    // 64 KB otherwise.
    bool target = hasUsage(info.usage, TextureUsage::RenderTarget | TextureUsage::DepthStencil);
    uint64_t alignment = info.sampleCount > 1                ? msaaAlignment
                         : !target && required.size <= 65536 ? smallTextureAlignment
                                                             : textureAlignment;
    if (required.align > alignment)
    {
        alignment = required.align;
    }
    return {alignUp(required.size, alignment), alignment};
}

Result<AttachmentViewCommon*> createAttachmentView(GraphicsDeviceCommon* common, const AttachmentViewDesc& desc)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    auto* texture = static_cast<TextureImpl*>(desc.texture);
    auto* view = device.instance->allocator.create<AttachmentViewImpl>();
    if (!view)
    {
        return Status::OutOfHostMemory;
    }
    view->device = &device;
    view->functions = device.functions;
    if (desc.format == texture->format)
    {
        view->texture = texture->texture;
        return static_cast<AttachmentViewCommon*>(view);
    }
    @autoreleasepool
    {
        // Another format: a view of the whole texture; the render pass
        // still picks the mip and layers.
        view->texture = [texture->texture newTextureViewWithPixelFormat:toMTLPixelFormat(desc.format)];
        if (!view->texture)
        {
            device.instance->allocator.destroy(view);
            return Status::OutOfDeviceMemory;
        }
        view->texture.label = toNSString(desc.debugName);
    }
    return static_cast<AttachmentViewCommon*>(view);
}

void destroyAttachmentView(GraphicsDeviceCommon* common, AttachmentViewCommon* object)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    auto* view = static_cast<AttachmentViewImpl*>(object);
    view->texture = nil;
    destroyObject(device.instance, view);
}

} // namespace slag::metal
