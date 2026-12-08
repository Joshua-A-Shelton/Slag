// Entry points the Metal backend doesn't implement yet (ADR 0074): each
// fails with Unsupported, or does nothing when it can't fail. They move into
// their own Metal*.mm files as the backend grows; initializeDevice failing
// keeps every later call from being reached.

#include "metal/MetalBackend.h"

#pragma clang diagnostic ignored "-Wunused-parameter"

namespace slag::metal {

Result<void> initializeDevice(GraphicsDeviceCommon* device, const GraphicsDeviceInitDesc& desc)
{
    return Status::Unsupported;
}

void shutdownDevice(GraphicsDeviceCommon* device) {}

MemoryBudget memoryBudget(const GraphicsDeviceCommon* device)
{
    return {};
}

Result<void> deviceWaitIdle(GraphicsDeviceCommon* device)
{
    return Status::Unsupported;
}

Result<void> queueWaitIdle(CommandQueueCommon* queue)
{
    return Status::Unsupported;
}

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

Result<SemaphoreCommon*> createSemaphore(GraphicsDeviceCommon* device, const SemaphoreDesc& desc)
{
    return Status::Unsupported;
}

void destroySemaphore(GraphicsDeviceCommon* device, SemaphoreCommon* semaphore) {}

uint64_t semaphoreValue(const SemaphoreCommon* semaphore)
{
    return 0;
}

Result<void> signalSemaphore(SemaphoreCommon* semaphore, uint64_t value)
{
    return Status::Unsupported;
}

Result<void> waitSemaphores(GraphicsDeviceCommon* device, std::span<const SemaphoreValue> values, WaitMode mode,
                            uint64_t timeoutNs)
{
    return Status::Unsupported;
}

Result<MemoryBlockCommon*> createMemoryBlock(GraphicsDeviceCommon* device, const MemoryBlockDesc& desc)
{
    return Status::Unsupported;
}

void destroyMemoryBlock(GraphicsDeviceCommon* device, MemoryBlockCommon* memoryBlock) {}

Result<BufferCommon*> createBuffer(GraphicsDeviceCommon* device, const BufferDesc& desc)
{
    return Status::Unsupported;
}

void destroyBuffer(GraphicsDeviceCommon* device, BufferCommon* buffer) {}

PlacementInfo bufferPlacementInfo(const GraphicsDeviceCommon* device, const BufferDesc& desc)
{
    return {};
}

Result<TextureCommon*> createTexture(GraphicsDeviceCommon* device, const TextureCreateInfo& info)
{
    return Status::Unsupported;
}

void destroyTexture(GraphicsDeviceCommon* device, TextureCommon* texture) {}

PlacementInfo texturePlacementInfo(const GraphicsDeviceCommon* device, const TextureCreateInfo& info)
{
    return {};
}

Result<AttachmentViewCommon*> createAttachmentView(GraphicsDeviceCommon* device, const AttachmentViewDesc& desc)
{
    return Status::Unsupported;
}

void destroyAttachmentView(GraphicsDeviceCommon* device, AttachmentViewCommon* view) {}

Result<PipelineCommon*> createGraphicsPipeline(GraphicsDeviceCommon* device, const GraphicsPipelineDesc& desc)
{
    return Status::Unsupported;
}

size_t pipelineCacheData(const GraphicsDeviceCommon* device, std::span<std::byte> data)
{
    return 0;
}

Result<PipelineCommon*> createComputePipeline(GraphicsDeviceCommon* device, const ComputePipelineDesc& desc)
{
    return Status::Unsupported;
}

void destroyPipeline(GraphicsDeviceCommon* device, PipelineCommon* pipeline) {}

void writeBufferDescriptor(GraphicsDeviceCommon* device, uint32_t index, const BufferDescriptorInfo& info) {}

void writeTextureDescriptor(GraphicsDeviceCommon* device, uint32_t index, const TextureDescriptorInfo& info) {}

void writeSamplerDescriptor(GraphicsDeviceCommon* device, uint32_t index, const SamplerDescriptor& descriptor) {}

Result<CommandBufferCommon*> createCommandBuffer(GraphicsDeviceCommon* device, const CommandBufferDesc& desc)
{
    return Status::Unsupported;
}

void destroyCommandBuffer(GraphicsDeviceCommon* device, CommandBufferCommon* commandBuffer) {}

Result<void> beginCommandBuffer(CommandBufferCommon* commandBuffer)
{
    return Status::Unsupported;
}

Result<void> endCommandBuffer(CommandBufferCommon* commandBuffer)
{
    return Status::Unsupported;
}

Result<void> resetCommandBuffer(CommandBufferCommon* commandBuffer)
{
    return Status::Unsupported;
}

void cmdBindPipeline(CommandBufferCommon* commandBuffer, PipelineCommon* pipeline) {}

void cmdBeginRendering(CommandBufferCommon* commandBuffer, const RenderingDesc& desc, uint32_t width, uint32_t height,
                       uint32_t layerCount)
{}

void cmdEndRendering(CommandBufferCommon* commandBuffer) {}

void cmdBindVertexBuffers(CommandBufferCommon* commandBuffer, uint32_t firstSlot,
                          std::span<const VertexBufferBinding> bindings)
{}

void cmdBindIndexBuffer(CommandBufferCommon* commandBuffer, BufferCommon* buffer, uint64_t offset, uint64_t size,
                        IndexFormat format)
{}

void cmdSetViewports(CommandBufferCommon* commandBuffer, std::span<const Viewport> viewports) {}

void cmdSetScissors(CommandBufferCommon* commandBuffer, std::span<const Rect> scissors) {}

void cmdSetBlendConstant(CommandBufferCommon* commandBuffer, const float constant[4]) {}

void cmdSetStencilReference(CommandBufferCommon* commandBuffer, uint8_t reference) {}

void cmdSetDepthBounds(CommandBufferCommon* commandBuffer, float minDepth, float maxDepth) {}

void cmdDraw(CommandBufferCommon* commandBuffer, uint32_t vertexCount, uint32_t instanceCount, uint32_t firstVertex,
             uint32_t firstInstance)
{}

void cmdIndirect(CommandBufferCommon* commandBuffer, IndirectKind kind, BufferCommon* argumentBuffer,
                 uint64_t argumentOffset, uint32_t maxCount, BufferCommon* countBuffer, uint64_t countOffset)
{}

void cmdDrawIndexed(CommandBufferCommon* commandBuffer, uint32_t indexCount, uint32_t instanceCount,
                    uint32_t firstIndex, int32_t vertexOffset, uint32_t firstInstance)
{}

void cmdPushConstants(CommandBufferCommon* commandBuffer, const void* data, uint32_t size, uint32_t offset) {}

void cmdSetConstantBuffer(CommandBufferCommon* commandBuffer, uint64_t address, uint32_t size) {}

void cmdDispatch(CommandBufferCommon* commandBuffer, uint32_t x, uint32_t y, uint32_t z) {}

void cmdBarrier(CommandBufferCommon* commandBuffer, std::span<const GlobalBarrier> globalBarriers,
                std::span<const BufferBarrier> bufferBarriers, std::span<const TextureBarrier> textureBarriers)
{}

void cmdCopyBuffer(CommandBufferCommon* commandBuffer, BufferCommon* destination, uint64_t destinationOffset,
                   BufferCommon* source, uint64_t sourceOffset, uint64_t size)
{}

void cmdBeginLabel(CommandBufferCommon* commandBuffer, const char* name, const float* color) {}

void cmdEndLabel(CommandBufferCommon* commandBuffer) {}

void cmdInsertLabel(CommandBufferCommon* commandBuffer, const char* name, const float* color) {}

void cmdResolveTexture(CommandBufferCommon* commandBuffer, TextureCommon* destination, uint32_t destinationMip,
                       uint32_t destinationLayer, TextureCommon* source, uint32_t sourceLayer)
{}

void cmdCopyTexture(CommandBufferCommon* commandBuffer, const TextureLocation& destination,
                    const TextureLocation& source, uint32_t width, uint32_t height, uint32_t depth)
{}

void cmdCopyBufferTexture(CommandBufferCommon* commandBuffer, bool toTexture, const TextureLocation& texture,
                          const BufferLocation& buffer, uint32_t width, uint32_t height, uint32_t depth)
{}

Result<void> submit(CommandQueueCommon* queue, const SubmitDesc& desc)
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
