// Command buffers and submits (ADRs 0045, 0049, 0074). One MTL4CommandBuffer
// with its own allocator and argument table; render passes get render
// encoders, everything else one compute encoder (Metal 4 merges blit into
// it).

#include "common/Logging.h"
#include "metal/MetalBackend.h"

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
    if (has(sync, (BarrierSync::Copy | BarrierSync::Resolve)))
    {
        stages |= MTLStageBlit;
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

NSString* toNSString(const char* text)
{
    return [NSString stringWithUTF8String:text ? text : ""];
}

} // namespace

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
        tableDesc.maxBufferBindCount = 3;
        commandBuffer->arguments = [device.device newArgumentTableWithDescriptor:tableDesc error:&error];
        if (!commandBuffer->allocator || !commandBuffer->commandBuffer || !commandBuffer->arguments)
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
    endEncoders(*commandBuffer);
    // Barriers after the last encoder have nothing left to order here; the
    // next submit starts after this one anyway (ADR 0049).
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
    commandBuffer->pipeline = nullptr;
    commandBuffer->encoderPipeline = nullptr;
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
                 uint32_t, BufferCommon*, uint64_t)
{
    auto& commandBuffer = *static_cast<CommandBufferImpl*>(object);
    if (kind != IndirectKind::Dispatch)
    {
        return; // indirect draws come with render passes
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
        [queue->queue
             commit:reinterpret_cast<__unsafe_unretained const id<MTL4CommandBuffer>*>(queue->commitList.data())
              count:queue->commitList.size()
            options:queue->commitOptions];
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
