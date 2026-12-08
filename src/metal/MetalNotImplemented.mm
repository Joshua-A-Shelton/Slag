// Entry points the Metal backend doesn't implement yet (ADR 0074): each
// fails with Unsupported, or does nothing when it can't fail. They move into
// their own Metal*.mm files as the backend grows.

#include "metal/MetalBackend.h"

#pragma clang diagnostic ignored "-Wunused-parameter"

namespace slag::metal {

void swapBufferNative(BufferCommon* a, BufferCommon* b) {}

void swapTextureNative(TextureCommon* a, TextureCommon* b) {}

void swapAttachmentViewNative(AttachmentViewCommon* a, AttachmentViewCommon* b) {}

void cmdRecordMoves(CommandBufferCommon* commandBuffer, const MoveEntry* moves, size_t count) {}

void poisonResourceSlot(GraphicsDeviceCommon* device, uint32_t index, const SlotDescription& description) {}

bool describeDeviceLoss(GraphicsDeviceCommon* device, char* text, size_t size)
{
    return false;
}

Result<QueryPoolCommon*> createQueryPool(GraphicsDeviceCommon* device, const QueryPoolDesc& desc)
{
    return Status::Unsupported;
}

void destroyQueryPool(GraphicsDeviceCommon* device, QueryPoolCommon* pool) {}

void cmdBeginQuery(CommandBufferCommon* commandBuffer, QueryPoolCommon* pool, uint32_t index) {}

void cmdEndQuery(CommandBufferCommon* commandBuffer, QueryPoolCommon* pool, uint32_t index) {}

void cmdWriteTimestamp(CommandBufferCommon* commandBuffer, QueryPoolCommon* pool, uint32_t index) {}

void cmdResolveQueries(CommandBufferCommon* commandBuffer, QueryPoolCommon* pool, uint32_t first, uint32_t count,
                       BufferCommon* buffer, uint64_t offset)
{}

uint64_t timestampFrequency(const CommandQueueCommon* queue)
{
    return 0;
}

Result<TimestampCalibration> calibrateTimestamps(const CommandQueueCommon* queue)
{
    return Status::Unsupported;
}

Result<SwapchainCommon*> createSwapchain(GraphicsDeviceCommon* device, const SwapchainDesc& desc)
{
    return Status::Unsupported;
}

void destroySwapchain(GraphicsDeviceCommon* device, SwapchainCommon* swapchain) {}

Result<void> reconfigureSwapchain(SwapchainCommon* swapchain, const SwapchainReconfigureDesc& desc)
{
    return Status::Unsupported;
}

Result<uint32_t> acquireImage(SwapchainCommon* swapchain)
{
    return Status::Unsupported;
}

Result<void> presentImage(CommandQueueCommon* queue, SwapchainCommon* swapchain, PresentMode mode)
{
    return Status::Unsupported;
}

uint32_t swapchainFormats(const GraphicsDeviceCommon* device, const NativeWindow& window,
                          std::span<SwapchainFormat> formats)
{
    return 0;
}

uint32_t presentModes(const GraphicsDeviceCommon* device, const NativeWindow& window, std::span<PresentMode> modes)
{
    return 0;
}

void setHdrMetadata(SwapchainCommon* swapchain, const HdrMetadata& metadata) {}

void setMaxFrameLatency(SwapchainCommon* swapchain, uint32_t frames) {}

Result<void> waitForNextFrame(SwapchainCommon* swapchain, uint64_t timeoutNs)
{
    return Status::Unsupported;
}

} // namespace slag::metal
