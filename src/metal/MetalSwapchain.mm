// Swapchains (ADRs 0055-0059, 0074) on a CAMetalLayer. Each image's
// Texture* and views stay the same; acquire puts the next drawable's
// texture behind them, since Metal hands out drawables, not fixed images.

#include "common/Logging.h"
#include "metal/MetalBackend.h"

#include <cmath>

namespace slag::metal {

namespace {

CAMetalLayer* layerOf(const NativeWindow& window)
{
    return window.kind == WindowKind::MetalLayer ? (__bridge CAMetalLayer*)reinterpret_cast<void*>(window.window) : nil;
}

PixelFormat srgbVariant(PixelFormat format)
{
    return format == PixelFormat::B8G8R8A8Unorm ? PixelFormat::B8G8R8A8UnormSrgb : PixelFormat::Undefined;
}

// ADR 0059's color spaces as layer color spaces; HDR ones need EDR.
CFStringRef colorSpaceName(ColorSpace colorSpace)
{
    switch (colorSpace)
    {
    case ColorSpace::Hdr10:
        return kCGColorSpaceITUR_2100_PQ;
    case ColorSpace::ScRgbLinear:
        return kCGColorSpaceExtendedLinearSRGB;
    case ColorSpace::SrgbNonlinear:
        break;
    }
    return kCGColorSpaceSRGB;
}

void destroyImages(GraphicsDeviceImpl& device, SwapchainImpl& swapchain)
{
    for (TextureCommon* texture : swapchain.textures)
    {
        destroyObject(device.instance, static_cast<TextureImpl*>(texture)); // the textures belong to the layer
    }
    swapchain.textures.clear();
    for (uint32_t i = 0; i < srgbCacheSize; ++i)
    {
        swapchain.cachedTextures[i] = nil;
        swapchain.cachedSrgbViews[i] = nil;
    }
}

// Sets up the layer and the image objects; shared by create and reconfigure.
Status configure(GraphicsDeviceImpl& device, SwapchainImpl& swapchain, uint32_t width, uint32_t height,
                 uint32_t imageCount, PixelFormat format, ColorSpace colorSpace, PresentMode presentMode)
{
    InstanceCommon& instance = *device.instance;
    if (format == PixelFormat::R8G8B8A8Unorm)
    {
        logMessage(messageSink(&instance), MessageSeverity::Error, MessageSource::Slag,
                   "slag: Swapchain: CAMetalLayer has no R8G8B8A8Unorm; use B8G8R8A8Unorm");
        return Status::Unsupported;
    }
    // macOS composites an RGB10A2 layer as opaque, whatever its alpha.
    if (swapchain.transparent && format == PixelFormat::R10G10B10A2Unorm)
    {
        logMessage(messageSink(&instance), MessageSeverity::Error, MessageSource::Slag,
                   "slag: Swapchain: macOS ignores R10G10B10A2Unorm's alpha, so a transparent swapchain can't use it; "
                   "use B8G8R8A8Unorm or R16G16B16A16Float (ADR 0076)");
        return Status::Unsupported;
    }
    if (presentMode == PresentMode::Mailbox)
    {
        logMessage(messageSink(&instance), MessageSeverity::Error, MessageSource::Slag,
                   "slag: Swapchain: Metal has no Mailbox present mode (ADR 0074)");
        return Status::Unsupported;
    }
    imageCount = imageCount > 3 ? 3 : imageCount; // maximumDrawableCount takes 2 or 3 (ADR 0056)
    @autoreleasepool
    {
        CAMetalLayer* layer = swapchain.layer;
        layer.device = device.device;
        layer.pixelFormat = toMTLPixelFormat(format);
        // Images are copy destinations too (ADR 0056).
        layer.framebufferOnly = NO;
        layer.opaque = !swapchain.transparent; // colors are premultiplied, as Slag's are (ADR 0076)
        layer.maximumDrawableCount = imageCount;
        layer.drawableSize = CGSizeMake(width, height);
        layer.displaySyncEnabled = presentMode == PresentMode::Fifo;
        CGColorSpaceRef space = CGColorSpaceCreateWithName(colorSpaceName(colorSpace));
        layer.colorspace = space;
        CGColorSpaceRelease(space);
        layer.wantsExtendedDynamicRangeContent = colorSpace != ColorSpace::SrgbNonlinear;
        if (colorSpace == ColorSpace::SrgbNonlinear)
        {
            layer.EDRMetadata = nil;
        }
    }
    destroyImages(device, swapchain);
    PixelFormat srgb = srgbVariant(format);
    for (uint32_t i = 0; i < imageCount; ++i)
    {
        auto* texture = instance.allocator.create<TextureImpl>();
        if (!texture || !swapchain.textures.pushBack(texture))
        {
            instance.allocator.destroy(texture);
            return Status::OutOfHostMemory;
        }
        texture->device = &device;
        texture->functions = device.functions;
        texture->swapchainImage = true;
        texture->type = TextureType::Texture2D;
        texture->format = format;
        texture->width = width;
        texture->height = height;
        texture->usage = TextureUsage::RenderTarget;
        if (srgb != PixelFormat::Undefined)
        {
            texture->castableFormats[0] = srgb;
            texture->castableCount = 1;
        }
    }
    // displaySyncEnabled can change before any present.
    swapchain.switchableModes[0] = PresentMode::Fifo;
    swapchain.switchableModes[1] = PresentMode::Immediate;
    swapchain.switchableCount = 2;
    swapchain.nextImage = 0;
    return Status::Ok;
}

// The sRGB view of a drawable texture, from the cache or made once.
id<MTLTexture> srgbView(SwapchainImpl& swapchain, id<MTLTexture> texture)
{
    for (uint32_t i = 0; i < srgbCacheSize; ++i)
    {
        if (swapchain.cachedTextures[i] == texture)
        {
            return swapchain.cachedSrgbViews[i];
        }
    }
    // sRGB casts need no PixelFormatView usage.
    id<MTLTexture> view = [texture newTextureViewWithPixelFormat:MTLPixelFormatBGRA8Unorm_sRGB];
    uint32_t entry = swapchain.nextCacheEntry++ % srgbCacheSize;
    swapchain.cachedTextures[entry] = texture;
    swapchain.cachedSrgbViews[entry] = view;
    return view;
}

void putUint16(uint8_t*& out, float value)
{
    long rounded = std::lround(value);
    uint16_t v = static_cast<uint16_t>(rounded < 0 ? 0 : rounded > 0xFFFF ? 0xFFFF : rounded);
    *out++ = static_cast<uint8_t>(v >> 8);
    *out++ = static_cast<uint8_t>(v);
}

void putUint32(uint8_t*& out, double value)
{
    double clamped = value < 0.0 ? 0.0 : value > 4294967295.0 ? 4294967295.0 : value;
    auto v = static_cast<uint32_t>(std::llround(clamped));
    *out++ = static_cast<uint8_t>(v >> 24);
    *out++ = static_cast<uint8_t>(v >> 16);
    *out++ = static_cast<uint8_t>(v >> 8);
    *out++ = static_cast<uint8_t>(v);
}

} // namespace

Result<SwapchainCommon*> createSwapchain(GraphicsDeviceCommon* common, const SwapchainDesc& desc)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    CAMetalLayer* layer = layerOf(desc.window);
    if (!layer)
    {
        logMessage(messageSink(device.instance), MessageSeverity::Error, MessageSource::Slag,
                   "slag: GraphicsDevice::createSwapchain: Metal presents to a WindowKind::MetalLayer window");
        return Status::Unsupported;
    }
    auto* swapchain = device.instance->allocator.create<SwapchainImpl>();
    if (!swapchain)
    {
        return Status::OutOfHostMemory;
    }
    swapchain->device = &device;
    swapchain->functions = device.functions;
    swapchain->textures = Vector<TextureCommon*>(&device.instance->allocator);
    swapchain->views = Vector<AttachmentView*>(&device.instance->allocator);
    swapchain->srgbViews = Vector<AttachmentView*>(&device.instance->allocator);
    swapchain->layer = layer;
    swapchain->transparent = desc.transparent;
    swapchain->presented = dispatch_semaphore_create(0);
    Status status = configure(device, *swapchain, desc.width, desc.height, desc.minImageCount, desc.format,
                              desc.colorSpace, desc.presentMode);
    if (status != Status::Ok)
    {
        destroyImages(device, *swapchain);
        destroyObject(device.instance, swapchain);
        return status;
    }
    // Metal 4 makes nothing resident by itself, drawables included.
    [static_cast<CommandQueueImpl*>(desc.queue)->queue addResidencySet:layer.residencySet];
    return static_cast<SwapchainCommon*>(swapchain);
}

void destroySwapchain(GraphicsDeviceCommon* common, SwapchainCommon* object)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    auto* swapchain = static_cast<SwapchainImpl*>(object);
    [static_cast<CommandQueueImpl*>(swapchain->queue)->queue removeResidencySet:swapchain->layer.residencySet];
    destroyImages(device, *swapchain);
    swapchain->drawable = nil;
    swapchain->layer = nil;
    swapchain->presented = nil;
    destroyObject(device.instance, swapchain);
}

Result<void> reconfigureSwapchain(SwapchainCommon* object, const SwapchainReconfigureDesc& desc)
{
    auto* swapchain = static_cast<SwapchainImpl*>(object);
    return configure(*static_cast<GraphicsDeviceImpl*>(swapchain->device), *swapchain, desc.width, desc.height,
                     desc.minImageCount, desc.format, desc.colorSpace, desc.presentMode);
}

// nextDrawable waits for a free drawable (up to a second). Images are
// handed out in turn; whichever drawable comes back goes behind the image.
Result<uint32_t> acquireImage(SwapchainCommon* object)
{
    auto* swapchain = static_cast<SwapchainImpl*>(object);
    @autoreleasepool
    {
        id<CAMetalDrawable> drawable = [swapchain->layer nextDrawable];
        if (!drawable)
        {
            logMessage(messageSink(swapchain->device->instance), MessageSeverity::Warning, MessageSource::Slag,
                       "slag: Swapchain::acquire: no drawable within a second; reconfigure the swapchain");
            return Status::OutOfDate;
        }
        id<MTLTexture> texture = drawable.texture;
        if (texture.width != swapchain->width || texture.height != swapchain->height)
        {
            return Status::OutOfDate; // the layer resized its drawables; the drawable is dropped
        }
        swapchain->drawable = drawable;
        uint32_t index = swapchain->nextImage;
        swapchain->nextImage = (index + 1) % static_cast<uint32_t>(swapchain->textures.size());
        static_cast<TextureImpl*>(swapchain->textures[index])->texture = texture;
        static_cast<AttachmentViewImpl*>(static_cast<AttachmentViewCommon*>(swapchain->views[index]))->target = texture;
        if (index < swapchain->srgbViews.size() && swapchain->srgbViews[index])
        {
            static_cast<AttachmentViewImpl*>(static_cast<AttachmentViewCommon*>(swapchain->srgbViews[index]))->target =
                srgbView(*swapchain, texture);
        }
        // The window changed size without the drawables following: still
        // usable, but reconfigure soon.
        CGSize bounds = swapchain->layer.bounds.size;
        CGFloat scale = swapchain->layer.contentsScale;
        if (std::lround(bounds.width * scale) != long(swapchain->width) ||
            std::lround(bounds.height * scale) != long(swapchain->height))
        {
            return Result<uint32_t>(Status::Suboptimal, index);
        }
        return index;
    }
}

// The work that used the drawable was committed before this, on this queue
// (ADR 0057); signalDrawable marks it done, then the layer presents it.
Result<void> presentImage(CommandQueueCommon* common, SwapchainCommon* object, PresentMode mode)
{
    auto* queue = static_cast<CommandQueueImpl*>(common);
    auto* swapchain = static_cast<SwapchainImpl*>(object);
    id<CAMetalDrawable> drawable = swapchain->drawable;
    swapchain->drawable = nil; // the layer reuses only drawables nothing holds
    if (!drawable)
    {
        return Status::OutOfDate;
    }
    swapchain->layer.displaySyncEnabled = mode == PresentMode::Fifo;
    dispatch_semaphore_t presented = swapchain->presented;
    [drawable addPresentedHandler:^(id<MTLDrawable>) {
      dispatch_semaphore_signal(presented);
    }];
    [queue->queue signalDrawable:drawable];
    [drawable present];
    ++swapchain->presentCount;
    if (queue->device->lost)
    {
        return Status::DeviceLost;
    }
    return {};
}

void waitForDrawables(CommandQueueImpl& queue, std::span<Swapchain* const> swapchains)
{
    for (Swapchain* object : swapchains)
    {
        auto* swapchain = static_cast<SwapchainImpl*>(static_cast<SwapchainCommon*>(object));
        if (swapchain->drawable)
        {
            [queue.queue waitForDrawable:swapchain->drawable];
        }
    }
}

uint32_t swapchainFormats(const GraphicsDeviceCommon*, const NativeWindow& window, std::span<SwapchainFormat> formats)
{
    if (!layerOf(window))
    {
        return 0;
    }
    // CAMetalLayer's formats that Slag has (no R8G8B8A8Unorm), with the
    // color spaces the layer can composite (ADR 0059).
    const SwapchainFormat supported[] = {
        {PixelFormat::B8G8R8A8Unorm, ColorSpace::SrgbNonlinear},
        {PixelFormat::R10G10B10A2Unorm, ColorSpace::SrgbNonlinear},
        {PixelFormat::R10G10B10A2Unorm, ColorSpace::Hdr10},
        {PixelFormat::R16G16B16A16Float, ColorSpace::SrgbNonlinear},
        {PixelFormat::R16G16B16A16Float, ColorSpace::ScRgbLinear},
    };
    constexpr uint32_t count = sizeof(supported) / sizeof(supported[0]);
    for (uint32_t i = 0; i < count && i < formats.size(); ++i)
    {
        formats[i] = supported[i];
    }
    return count;
}

uint32_t presentModes(const GraphicsDeviceCommon*, const NativeWindow& window, std::span<PresentMode> modes)
{
    if (!layerOf(window))
    {
        return 0;
    }
    // displaySyncEnabled on or off; Metal has no Mailbox.
    const PresentMode supported[] = {PresentMode::Fifo, PresentMode::Immediate};
    for (uint32_t i = 0; i < 2 && i < modes.size(); ++i)
    {
        modes[i] = supported[i];
    }
    return 2;
}

bool transparentSwapchain(const GraphicsDeviceCommon*, const NativeWindow& window)
{
    return layerOf(window) != nil;
}

// CAEDRMetadata's HDR10 form takes H.265's mastering display colour volume
// (D.2.28) and content light level (D.2.35) messages, big-endian.
void setHdrMetadata(SwapchainCommon* object, const HdrMetadata& metadata)
{
    auto* swapchain = static_cast<SwapchainImpl*>(object);
    if (swapchain->colorSpace == ColorSpace::SrgbNonlinear)
    {
        logMessage(messageSink(swapchain->device->instance), MessageSeverity::Info, MessageSource::Slag,
                   "slag: Swapchain::setHdrMetadata: skipped, the swapchain isn't HDR");
        return;
    }
    uint8_t display[24] = {};
    uint8_t* out = display;
    // Primaries in green, blue, red order, in units of 0.00002.
    const float* primaries[3] = {metadata.greenPrimary, metadata.bluePrimary, metadata.redPrimary};
    for (const float* primary : primaries)
    {
        putUint16(out, primary[0] / 0.00002f);
        putUint16(out, primary[1] / 0.00002f);
    }
    putUint16(out, metadata.whitePoint[0] / 0.00002f);
    putUint16(out, metadata.whitePoint[1] / 0.00002f);
    putUint32(out, double(metadata.maxMasteringLuminance) * 10000.0); // units of 0.0001 nits
    putUint32(out, double(metadata.minMasteringLuminance) * 10000.0);
    uint8_t content[4] = {};
    out = content;
    putUint16(out, metadata.maxContentLightLevel);
    putUint16(out, metadata.maxFrameAverageLightLevel);
    @autoreleasepool
    {
        // 1.0 is 80 nits in scRGB; PQ values are absolute, so the scale
        // only relates them to SDR white (taken as 100 nits).
        float scale = swapchain->colorSpace == ColorSpace::ScRgbLinear ? 80.0f : 100.0f;
        swapchain->layer.EDRMetadata =
            [CAEDRMetadata HDR10MetadataWithDisplayInfo:[NSData dataWithBytes:display length:sizeof(display)]
                                            contentInfo:[NSData dataWithBytes:content length:sizeof(content)]
                                     opticalOutputScale:scale];
    }
}

void setMaxFrameLatency(SwapchainCommon* object, uint32_t frames)
{
    static_cast<SwapchainImpl*>(object)->maxFrameLatency = frames;
}

// Waits until no more than maxFrameLatency presents are outstanding, as
// Vulkan's present wait does (ADR 0057).
Result<void> waitForNextFrame(SwapchainCommon* object, uint64_t timeoutNs)
{
    auto* swapchain = static_cast<SwapchainImpl*>(object);
    if (swapchain->presentCount < swapchain->maxFrameLatency)
    {
        return {};
    }
    uint64_t target = swapchain->presentCount - swapchain->maxFrameLatency + 1;
    dispatch_time_t deadline = timeoutNs > uint64_t(INT64_MAX)
                                   ? DISPATCH_TIME_FOREVER
                                   : dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(timeoutNs));
    while (swapchain->presentedSeen < target)
    {
        Status status =
            waitUnlessLost(*static_cast<GraphicsDeviceImpl*>(swapchain->device), swapchain->presented, 1, deadline);
        if (status != Status::Ok)
        {
            return status;
        }
        ++swapchain->presentedSeen;
    }
    return {};
}

} // namespace slag::metal
