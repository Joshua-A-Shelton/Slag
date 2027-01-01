// Command buffers and submits (ADRs 0045, 0049, 0074). One MTL4CommandBuffer
// with its own allocator and argument table; render passes get render
// encoders, everything else one compute encoder (Metal 4 merges blit into
// it).

#include "common/Formats.h"
#include "common/Logging.h"
#include "metal/MetalBackend.h"

#include <slag/Limits.h>

#include <cstring>

namespace slag::metal {

namespace {

constexpr uint64_t pushChunkSize = 64 * 1024;
// Constant buffer addresses keep D3D12's alignment (alignment::constantBuffer).
constexpr uint64_t pushAlignment = 256;

constexpr MTLStages computeStages = MTLStageDispatch | MTLStageBlit;
constexpr MTLStages renderStages = MTLStageVertex | MTLStageFragment;

template <class Flags>
bool has(Flags value, Flags bits)
{
    return (value & bits) != Flags{};
}

// ADR 0049's sync scopes as Metal stages. Index and vertex input belong to
// the vertex stage; depth/stencil and render targets to the fragment stage.
MTLStages toStages(BarrierSync sync)
{
    if (has(sync, BarrierSync::All))
    {
        return MTLStageAll;
    }
    MTLStages stages = 0;
    if (has(sync, (BarrierSync::Draw | BarrierSync::AllShading)))
    {
        stages |= MTLStageVertex | MTLStageFragment;
    }
    if (has(sync, (BarrierSync::IndexInput | BarrierSync::VertexShading | BarrierSync::NonPixelShading)))
    {
        stages |= MTLStageVertex;
    }
    if (has(sync, (BarrierSync::PixelShading | BarrierSync::DepthStencil | BarrierSync::RenderTarget)))
    {
        stages |= MTLStageFragment;
    }
    if (has(sync, (BarrierSync::ComputeShading | BarrierSync::AllShading | BarrierSync::NonPixelShading)))
    {
        stages |= MTLStageDispatch;
    }
    if (has(sync, BarrierSync::Copy))
    {
        stages |= MTLStageBlit;
    }
    if (has(sync, BarrierSync::Resolve))
    {
        stages |= MTLStageFragment; // resolves are render pass store actions (ADR 0074)
    }
    if (has(sync, BarrierSync::ExecuteIndirect))
    {
        stages |= MTLStageVertex | MTLStageDispatch; // where indirect arguments are read
    }
    return stages;
}

// Writes are flushed to the device for the later stages; reads need nothing.
MTL4VisibilityOptions visibility(BarrierAccess before)
{
    constexpr BarrierAccess writes = BarrierAccess::ShaderWrite | BarrierAccess::RenderTarget |
                                     BarrierAccess::DepthStencilWrite | BarrierAccess::CopyDest |
                                     BarrierAccess::ResolveDest;
    return has(before, writes) ? MTL4VisibilityOptionDevice : MTL4VisibilityOptionNone;
}

void releaseChunks(CommandBufferImpl& commandBuffer)
{
    for (void* chunk : commandBuffer.pushChunks)
    {
        id<MTLBuffer> buffer = (__bridge_transfer id<MTLBuffer>)chunk;
        (void)buffer; // released at the end of this scope
    }
    commandBuffer.pushChunks.clear();
}

} // namespace

void addBarrier(CommandBufferImpl& commandBuffer, BarrierSync syncBefore, BarrierSync syncAfter,
                BarrierAccess accessBefore)
{
    MTLStages before = toStages(syncBefore);
    MTLStages after = toStages(syncAfter);
    if (!before || !after)
    {
        return; // nothing earlier to wait for, or nothing later waits
    }
    MTL4VisibilityOptions options = visibility(accessBefore);
    if (after & computeStages)
    {
        MTLStages computeAfter = after & computeStages;
        if (commandBuffer.computeEncoder)
        {
            // Earlier encoders, then earlier work in this one.
            [commandBuffer.computeEncoder barrierAfterQueueStages:before
                                                     beforeStages:computeAfter
                                                visibilityOptions:options];
            [commandBuffer.computeEncoder barrierAfterEncoderStages:before
                                                beforeEncoderStages:computeAfter
                                                  visibilityOptions:options];
            // Later encoders, after earlier work in this one.
            [commandBuffer.computeEncoder barrierAfterStages:before
                                           beforeQueueStages:computeAfter
                                           visibilityOptions:options];
        }
        else
        {
            commandBuffer.pendingCompute.before |= before;
            commandBuffer.pendingCompute.after |= computeAfter;
            commandBuffer.pendingCompute.visibility |= options;
        }
    }
    if (after & renderStages)
    {
        // Barriers are recorded outside render passes, so a render encoder
        // is never open here.
        commandBuffer.pendingRender.before |= before;
        commandBuffer.pendingRender.after |= after & renderStages;
        commandBuffer.pendingRender.visibility |= options;
    }
}

void endEncoders(CommandBufferImpl& commandBuffer)
{
    if (commandBuffer.computeEncoder)
    {
        [commandBuffer.computeEncoder endEncoding];
        commandBuffer.computeEncoder = nil;
    }
    if (commandBuffer.renderEncoder)
    {
        [commandBuffer.renderEncoder endEncoding];
        commandBuffer.renderEncoder = nil;
    }
}

void passOnBarriers(CommandBufferImpl& commandBuffer)
{
    const PendingBarrier held[] = {commandBuffer.pendingCompute, commandBuffer.pendingRender};
    commandBuffer.pendingCompute = {};
    commandBuffer.pendingRender = {};
    for (const PendingBarrier& pending : held)
    {
        if (pending.before)
        {
            [computeEncoder(commandBuffer) barrierAfterStages:pending.before
                                            beforeQueueStages:pending.after
                                            visibilityOptions:pending.visibility];
        }
    }
}

void applyPendingRender(CommandBufferImpl& commandBuffer, id<MTL4RenderCommandEncoder> encoder)
{
    PendingBarrier& pending = commandBuffer.pendingRender;
    if (pending.before)
    {
        [encoder barrierAfterQueueStages:pending.before
                            beforeStages:pending.after
                       visibilityOptions:pending.visibility];
        pending = {};
    }
}

id<MTL4ComputeCommandEncoder> computeEncoder(CommandBufferImpl& commandBuffer)
{
    if (!commandBuffer.computeEncoder)
    {
        commandBuffer.computeEncoder = [commandBuffer.commandBuffer computeCommandEncoder];
        commandBuffer.encoderPipeline = nullptr;
        [commandBuffer.computeEncoder setArgumentTable:commandBuffer.arguments];
        PendingBarrier& pending = commandBuffer.pendingCompute;
        if (pending.before)
        {
            [commandBuffer.computeEncoder barrierAfterQueueStages:pending.before
                                                     beforeStages:pending.after
                                                visibilityOptions:pending.visibility];
            pending = {};
        }
    }
    return commandBuffer.computeEncoder;
}

Status flushPushConstants(CommandBufferImpl& commandBuffer)
{
    if (!commandBuffer.pushDirty)
    {
        return Status::Ok;
    }
    if (commandBuffer.pushOffset + sizeof(commandBuffer.pushData) > pushChunkSize)
    {
        ++commandBuffer.pushChunk;
        commandBuffer.pushOffset = 0;
    }
    if (commandBuffer.pushChunk == commandBuffer.pushChunks.size())
    {
        // Warm-up only: chunks are kept across reset().
        auto& device = *static_cast<GraphicsDeviceImpl*>(commandBuffer.device);
        id<MTLBuffer> chunk = [device.device newBufferWithLength:pushChunkSize
                                                         options:resourceOptions(MemoryKind::Upload)];
        if (!chunk)
        {
            return Status::OutOfDeviceMemory;
        }
        chunk.label = @"slag push constants";
        void* retained = (__bridge_retained void*)chunk;
        if (!commandBuffer.pushChunks.pushBack(retained))
        {
            (void)(__bridge_transfer id<MTLBuffer>)retained; // undo the retain
            return Status::OutOfHostMemory;
        }
        addResidency(device, chunk);
    }
    id<MTLBuffer> chunk = (__bridge id<MTLBuffer>)commandBuffer.pushChunks[commandBuffer.pushChunk];
    std::memcpy(static_cast<uint8_t*>(chunk.contents) + commandBuffer.pushOffset, commandBuffer.pushData,
                sizeof(commandBuffer.pushData));
    [commandBuffer.arguments setAddress:chunk.gpuAddress + commandBuffer.pushOffset atIndex:0];
    commandBuffer.pushOffset += (sizeof(commandBuffer.pushData) + pushAlignment - 1) / pushAlignment * pushAlignment;
    commandBuffer.pushDirty = false;
    return Status::Ok;
}

Result<CommandBufferCommon*> createCommandBuffer(GraphicsDeviceCommon* common, const CommandBufferDesc& desc)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    auto* commandBuffer = device.instance->allocator.create<CommandBufferImpl>();
    if (!commandBuffer)
    {
        return Status::OutOfHostMemory;
    }
    commandBuffer->device = &device;
    commandBuffer->functions = device.functions;
    commandBuffer->queueType = desc.queueType;
    commandBuffer->pushChunks = Vector<void*>(&device.instance->allocator);
    @autoreleasepool
    {
        NSError* error = nil;
        commandBuffer->allocator = [device.device newCommandAllocator];
        commandBuffer->commandBuffer = [device.device newCommandBuffer];
        MTL4ArgumentTableDescriptor* tableDesc = [MTL4ArgumentTableDescriptor new];
        tableDesc.maxBufferBindCount = vertexBufferBase + limits::maxVertexBufferSlots;
        // Vertex buffers carry their strides (ADR 0038). Without this,
        // setAddress:attributeStride:atIndex: writes past the table, which
        // Metal doesn't check: wrong vertices and heap corruption on a Mac.
        tableDesc.supportAttributeStrides = YES;
        commandBuffer->arguments = [device.device newArgumentTableWithDescriptor:tableDesc error:&error];
        commandBuffer->queryFence = [device.device newFence];
        if (!commandBuffer->allocator || !commandBuffer->commandBuffer || !commandBuffer->arguments ||
            !commandBuffer->queryFence)
        {
            device.instance->allocator.destroy(commandBuffer);
            return Status::OutOfDeviceMemory;
        }
        if (desc.debugName && *desc.debugName)
        {
            commandBuffer->commandBuffer.label = toNSString(desc.debugName);
        }
    }
    return static_cast<CommandBufferCommon*>(commandBuffer);
}

void destroyCommandBuffer(GraphicsDeviceCommon* common, CommandBufferCommon* object)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    auto* commandBuffer = static_cast<CommandBufferImpl*>(object);
    for (void* chunk : commandBuffer->pushChunks)
    {
        removeResidency(device, (__bridge id<MTLBuffer>)chunk);
    }
    releaseChunks(*commandBuffer);
    commandBuffer->computeEncoder = nil;
    commandBuffer->renderEncoder = nil;
    commandBuffer->arguments = nil;
    commandBuffer->commandBuffer = nil;
    commandBuffer->allocator = nil;
    destroyObject(device.instance, commandBuffer);
}

Result<void> beginCommandBuffer(CommandBufferCommon* object)
{
    auto* commandBuffer = static_cast<CommandBufferImpl*>(object);
    auto& device = *static_cast<GraphicsDeviceImpl*>(commandBuffer->device);
    [commandBuffer->commandBuffer beginCommandBufferWithAllocator:commandBuffer->allocator];
    // The heaps stay bound for the whole recording (ADR 0029).
    [commandBuffer->arguments setAddress:device.heapAddresses.gpuAddress atIndex:2];
    return {};
}

Result<void> endCommandBuffer(CommandBufferCommon* object)
{
    auto* commandBuffer = static_cast<CommandBufferImpl*>(object);
    // Barriers still held are for later command buffers in the same submit.
    // Around a suspended or resumed pass they can't be: a compute encoder
    // there would fault, and none may be recorded after it (ADR 0046).
    if (!commandBuffer->suspendsPass && !commandBuffer->resumesPass)
    {
        passOnBarriers(*commandBuffer);
    }
    endEncoders(*commandBuffer);
    commandBuffer->pendingCompute = {};
    commandBuffer->pendingRender = {};
    [commandBuffer->commandBuffer endCommandBuffer];
    return {};
}

Result<void> resetCommandBuffer(CommandBufferCommon* object)
{
    auto* commandBuffer = static_cast<CommandBufferImpl*>(object);
    // The user resets only once the GPU is done (ADR 0045).
    [commandBuffer->allocator reset];
    commandBuffer->computeEncoder = nil;
    commandBuffer->renderEncoder = nil;
    commandBuffer->pipeline = nullptr;
    commandBuffer->encoderPipeline = nullptr;
    commandBuffer->blendConstantSet = false;
    commandBuffer->stencilReference = 0;
    commandBuffer->depthBounds[0] = 0.0f;
    commandBuffer->depthBounds[1] = 1.0f;
    commandBuffer->indexAddress = 0;
    commandBuffer->indexLength = 0;
    commandBuffer->pendingCompute = {};
    commandBuffer->pendingRender = {};
    commandBuffer->pushDirty = false;
    commandBuffer->pushChunk = 0;
    commandBuffer->pushOffset = 0;
    return {};
}

void cmdPushConstants(CommandBufferCommon* object, const void* data, uint32_t size, uint32_t offset)
{
    auto* commandBuffer = static_cast<CommandBufferImpl*>(object);
    std::memcpy(commandBuffer->pushData + offset, data, size);
    commandBuffer->pushDirty = true;
}

void cmdBindPipeline(CommandBufferCommon* object, PipelineCommon* pipeline)
{
    // Set on the encoder at the next dispatch (or, for graphics, draw),
    // since the encoder may not be open yet.
    static_cast<CommandBufferImpl*>(object)->pipeline = static_cast<PipelineImpl*>(pipeline);
}

namespace {

// The compute encoder, with the bound pipeline and push constants set.
id<MTL4ComputeCommandEncoder> prepareDispatch(CommandBufferImpl& commandBuffer)
{
    id<MTL4ComputeCommandEncoder> encoder = computeEncoder(commandBuffer);
    if (commandBuffer.encoderPipeline != commandBuffer.pipeline)
    {
        [encoder setComputePipelineState:commandBuffer.pipeline->compute];
        commandBuffer.encoderPipeline = commandBuffer.pipeline;
    }
    if (flushPushConstants(commandBuffer) != Status::Ok)
    {
        logMessage(messageSink(commandBuffer.device->instance), MessageSeverity::Error, MessageSource::Slag,
                   "slag: CommandBuffer: out of memory for push constants; the dispatch reads stale ones");
    }
    return encoder;
}

} // namespace

void cmdDispatch(CommandBufferCommon* object, uint32_t x, uint32_t y, uint32_t z)
{
    auto& commandBuffer = *static_cast<CommandBufferImpl*>(object);
    id<MTL4ComputeCommandEncoder> encoder = prepareDispatch(commandBuffer);
    [encoder dispatchThreadgroups:MTLSizeMake(x, y, z)
            threadsPerThreadgroup:commandBuffer.pipeline->threadsPerThreadgroup];
}

void cmdIndirect(CommandBufferCommon* object, IndirectKind kind, BufferCommon* argumentBuffer, uint64_t argumentOffset,
                 uint32_t maxCount, BufferCommon*, uint64_t)
{
    auto& commandBuffer = *static_cast<CommandBufferImpl*>(object);
    if (kind != IndirectKind::Dispatch)
    {
        // At most one draw without multiDrawIndirect (validated).
        if (maxCount == 0)
        {
            return;
        }
        cmdIndirectDraw(commandBuffer, kind, argumentBuffer->gpuAddress + argumentOffset);
        return;
    }
    // D3D12's dispatch arguments are three uint32 group counts, as Metal's.
    id<MTL4ComputeCommandEncoder> encoder = prepareDispatch(commandBuffer);
    [encoder dispatchThreadgroupsWithIndirectBuffer:argumentBuffer->gpuAddress + argumentOffset
                              threadsPerThreadgroup:commandBuffer.pipeline->threadsPerThreadgroup];
}

void cmdSetConstantBuffer(CommandBufferCommon* object, uint64_t address, uint32_t)
{
    // A bare address: Metal has no bounds for it (ADR 0073).
    auto* commandBuffer = static_cast<CommandBufferImpl*>(object);
    [commandBuffer->arguments setAddress:address atIndex:1];
}

void cmdBarrier(CommandBufferCommon* object, std::span<const GlobalBarrier> globalBarriers,
                std::span<const BufferBarrier> bufferBarriers, std::span<const TextureBarrier> textureBarriers)
{
    // Metal 4 orders stages, not resources, and has no texture layouts: every
    // barrier becomes a stage barrier.
    auto& commandBuffer = *static_cast<CommandBufferImpl*>(object);
    for (const GlobalBarrier& barrier : globalBarriers)
    {
        addBarrier(commandBuffer, barrier.syncBefore, barrier.syncAfter, barrier.accessBefore);
    }
    for (const BufferBarrier& barrier : bufferBarriers)
    {
        addBarrier(commandBuffer, barrier.syncBefore, barrier.syncAfter, barrier.accessBefore);
    }
    for (const TextureBarrier& barrier : textureBarriers)
    {
        addBarrier(commandBuffer, barrier.syncBefore, barrier.syncAfter, barrier.accessBefore);
    }
}

void cmdCopyBuffer(CommandBufferCommon* object, BufferCommon* destination, uint64_t destinationOffset,
                   BufferCommon* source, uint64_t sourceOffset, uint64_t size)
{
    auto& commandBuffer = *static_cast<CommandBufferImpl*>(object);
    [computeEncoder(commandBuffer) copyFromBuffer:static_cast<BufferImpl*>(source)->buffer
                                     sourceOffset:sourceOffset
                                         toBuffer:static_cast<BufferImpl*>(destination)->buffer
                                destinationOffset:destinationOffset
                                             size:size];
}

namespace {

// Metal's slice is Slag's layer (cube faces included); 3D textures pick the
// slice through the origin's z.
MTLOrigin origin(const TextureLocation& location)
{
    return MTLOriginMake(location.x, location.y, location.z);
}

// Buffer copies of a depth/stencil texture name the plane.
MTLBlitOption planeOption(const TextureCommon& texture, TexturePlane plane)
{
    if (!hasTraits(texture.format, FormatTraits::Stencil))
    {
        return MTLBlitOptionNone;
    }
    return plane == TexturePlane::Stencil ? MTLBlitOptionStencilFromDepthStencil : MTLBlitOptionDepthFromDepthStencil;
}

} // namespace

// Texture-to-texture copies take whole texels, every plane (ADR 0048):
// Metal has no plane option here.
void cmdCopyTexture(CommandBufferCommon* object, const TextureLocation& destination, const TextureLocation& source,
                    uint32_t width, uint32_t height, uint32_t depth)
{
    auto& commandBuffer = *static_cast<CommandBufferImpl*>(object);
    [computeEncoder(commandBuffer) copyFromTexture:static_cast<TextureImpl*>(source.texture)->texture
                                       sourceSlice:source.layer
                                       sourceLevel:source.mip
                                      sourceOrigin:origin(source)
                                        sourceSize:MTLSizeMake(width, height, depth)
                                         toTexture:static_cast<TextureImpl*>(destination.texture)->texture
                                  destinationSlice:destination.layer
                                  destinationLevel:destination.mip
                                 destinationOrigin:origin(destination)];
}

void cmdCopyBufferTexture(CommandBufferCommon* object, bool toTexture, const TextureLocation& texture,
                          const BufferLocation& buffer, uint32_t width, uint32_t height, uint32_t depth)
{
    auto& commandBuffer = *static_cast<CommandBufferImpl*>(object);
    auto* textureObject = static_cast<TextureImpl*>(texture.texture);
    id<MTLBuffer> mtlBuffer = static_cast<BufferImpl*>(buffer.buffer)->buffer;
    // Slag's row pitch is in bytes, as Metal's is. Slices of a 3D copy are
    // rowPitch * rows apart (ADR 0048); other copies have one image.
    uint32_t block = blockDimension(textureObject->format);
    uint64_t rows = (height + block - 1) / block;
    uint64_t bytesPerImage = textureObject->type == TextureType::Texture3D ? buffer.rowPitch * rows : 0;
    MTLSize size = MTLSizeMake(width, height, depth);
    MTLBlitOption options = planeOption(*textureObject, texture.plane);
    id<MTL4ComputeCommandEncoder> encoder = computeEncoder(commandBuffer);
    if (toTexture)
    {
        [encoder copyFromBuffer:mtlBuffer
                   sourceOffset:buffer.offset
              sourceBytesPerRow:buffer.rowPitch
            sourceBytesPerImage:bytesPerImage
                     sourceSize:size
                      toTexture:textureObject->texture
               destinationSlice:texture.layer
               destinationLevel:texture.mip
              destinationOrigin:origin(texture)
                        options:options];
    }
    else
    {
        [encoder copyFromTexture:textureObject->texture
                         sourceSlice:texture.layer
                         sourceLevel:texture.mip
                        sourceOrigin:origin(texture)
                          sourceSize:size
                            toBuffer:mtlBuffer
                   destinationOffset:buffer.offset
              destinationBytesPerRow:buffer.rowPitch
            destinationBytesPerImage:bytesPerImage
                             options:options];
    }
}

// Labels span encoders, so they go on the command buffer. Metal has no
// label colors.
void cmdBeginLabel(CommandBufferCommon* object, const char* name, const float*)
{
    auto* commandBuffer = static_cast<CommandBufferImpl*>(object);
    @autoreleasepool
    {
        [commandBuffer->commandBuffer pushDebugGroup:toNSString(name)];
    }
}

void cmdEndLabel(CommandBufferCommon* object)
{
    auto* commandBuffer = static_cast<CommandBufferImpl*>(object);
    [commandBuffer->commandBuffer popDebugGroup];
}

void cmdInsertLabel(CommandBufferCommon* object, const char* name, const float* color)
{
    cmdBeginLabel(object, name, color);
    cmdEndLabel(object);
}

Result<void> submit(CommandQueueCommon* common, const SubmitDesc& desc)
{
    auto* queue = static_cast<CommandQueueImpl*>(common);
    // ADR 0049: a submit starts once earlier work on the queue has finished
    // and is visible, as at D3D12's ExecuteCommandLists boundaries. Metal 4
    // queues overlap command buffers, so each submit first waits for its
    // queue's event to pass everything committed before it.
    uint64_t boundary = ++queue->idleValue;
    [queue->queue signalEvent:queue->idleEvent value:boundary];
    [queue->queue waitForEvent:queue->idleEvent value:boundary];
    for (const SemaphoreValue& wait : desc.waits)
    {
        [queue->queue waitForEvent:static_cast<SemaphoreImpl*>(wait.semaphore)->event value:wait.value];
    }
    waitForDrawables(*queue, desc.acquiredSwapchains);
    if (!desc.commandBuffers.empty())
    {
        // One commit for all of them, as split render passes need (ADR 0073).
        queue->commitList.clear();
        for (CommandBuffer* commandBuffer : desc.commandBuffers)
        {
            if (!queue->commitList.pushBack(
                    (__bridge void*)static_cast<CommandBufferImpl*>(commandBuffer)->commandBuffer))
            {
                return Status::OutOfHostMemory;
            }
        }
        @autoreleasepool
        {
            MTL4CommitOptions* options = [MTL4CommitOptions new];
            [options addFeedbackHandler:queue->commitFeedback];
            dispatch_group_enter(queue->pendingCommits);
            [queue->queue
                 commit:reinterpret_cast<__unsafe_unretained const id<MTL4CommandBuffer>*>(queue->commitList.data())
                  count:queue->commitList.size()
                options:options];
        }
    }
    for (const SemaphoreValue& signal : desc.signals)
    {
        [queue->queue signalEvent:static_cast<SemaphoreImpl*>(signal.semaphore)->event value:signal.value];
    }
    if (queue->device->lost)
    {
        return Status::DeviceLost;
    }
    return {};
}

} // namespace slag::metal
