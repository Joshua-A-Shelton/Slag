// Queries (ADRs 0051, 0074): timestamps in Metal 4 counter heaps, occlusion
// counts in the device's visibility buffer.

#include "common/Logging.h"
#include "metal/MetalBackend.h"

#include <cstring>
#include <time.h>

namespace slag::metal {

namespace {

constexpr uint64_t resultSize = sizeof(uint64_t); // Slag's resolved query results

bool isUsed(const GraphicsDeviceImpl& device, uint32_t counter)
{
    return (device.occlusionUsed[counter / 64] >> (counter % 64)) & 1;
}

void markUsed(GraphicsDeviceImpl& device, uint32_t first, uint32_t count, bool used)
{
    for (uint32_t counter = first; counter < first + count; ++counter)
    {
        uint64_t bit = uint64_t(1) << (counter % 64);
        device.occlusionUsed[counter / 64] =
            used ? device.occlusionUsed[counter / 64] | bit : device.occlusionUsed[counter / 64] & ~bit;
    }
}

// The first run of `count` free counters (first fit), or occlusionQueryCount.
uint32_t findFree(const GraphicsDeviceImpl& device, uint32_t count)
{
    uint32_t run = 0;
    for (uint32_t counter = 0; counter < occlusionQueryCount; ++counter)
    {
        run = isUsed(device, counter) ? 0 : run + 1;
        if (run == count)
        {
            return counter + 1 - count;
        }
    }
    return occlusionQueryCount;
}

} // namespace

Result<QueryPoolCommon*> createQueryPool(GraphicsDeviceCommon* common, const QueryPoolDesc& desc)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    auto* pool = device.instance->allocator.create<QueryPoolImpl>();
    if (!pool)
    {
        return Status::OutOfHostMemory;
    }
    pool->device = &device;
    pool->functions = device.functions;
    if (desc.type == QueryType::Occlusion)
    {
        // A range of the device's counters; Metal 4 has no occlusion objects.
        {
            std::lock_guard<std::mutex> lock(device.queryLock);
            pool->first = findFree(device, desc.count);
            if (pool->first != occlusionQueryCount)
            {
                markUsed(device, pool->first, desc.count, true);
            }
        }
        if (pool->first == occlusionQueryCount)
        {
            logMessage(messageSink(device.instance), MessageSeverity::Error, MessageSource::Slag,
                       "slag: GraphicsDevice::createQueryPool: Metal devices hold %u occlusion queries in all, and %u "
                       "more don't fit (ADR 0074)",
                       occlusionQueryCount, desc.count);
            device.instance->allocator.destroy(pool);
            return Status::OutOfDeviceMemory;
        }
        // Every query starts at zero (ADR 0051); the GPU no longer uses this
        // range, as its last pool was destroyed after its work finished.
        std::memset(static_cast<uint8_t*>(device.visibilityBuffer.contents) + pool->first * resultSize, 0,
                    desc.count * resultSize);
        return static_cast<QueryPoolCommon*>(pool);
    }

    @autoreleasepool
    {
        // Resolved entries must be Slag's 64-bit results.
        if ([device.device sizeOfCounterHeapEntry:MTL4CounterHeapTypeTimestamp] != resultSize)
        {
            logMessage(messageSink(device.instance), MessageSeverity::Error, MessageSource::Slag,
                       "slag: GraphicsDevice::createQueryPool: Metal timestamp entries aren't 8 bytes on this device");
            device.instance->allocator.destroy(pool);
            return Status::Unsupported;
        }
        MTL4CounterHeapDescriptor* heapDesc = [MTL4CounterHeapDescriptor new];
        heapDesc.type = MTL4CounterHeapTypeTimestamp;
        heapDesc.count = desc.count;
        NSError* error = nil;
        pool->heap = [device.device newCounterHeapWithDescriptor:heapDesc error:&error];
        if (!pool->heap)
        {
            // Apple's feature set tables allow 32 counter heaps per process.
            logMessage(messageSink(device.instance), MessageSeverity::Error, MessageSource::Slag,
                       "slag: GraphicsDevice::createQueryPool: counter heap creation failed (Metal allows 32 per "
                       "process): %s",
                       error.localizedDescription.UTF8String);
            device.instance->allocator.destroy(pool);
            return Status::OutOfDeviceMemory;
        }
        if (desc.debugName && *desc.debugName)
        {
            pool->heap.label = toNSString(desc.debugName);
        }
    }
    return static_cast<QueryPoolCommon*>(pool);
}

void destroyQueryPool(GraphicsDeviceCommon* common, QueryPoolCommon* object)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    auto* pool = static_cast<QueryPoolImpl*>(object);
    if (pool->type == QueryType::Occlusion)
    {
        std::lock_guard<std::mutex> lock(device.queryLock);
        markUsed(device, pool->first, pool->count, false);
    }
    destroyObject(device.instance, pool);
}

// Counting: exact sample counts, as ADR 0051 requires.
void cmdBeginQuery(CommandBufferCommon* object, QueryPoolCommon* poolObject, uint32_t index)
{
    auto& commandBuffer = *static_cast<CommandBufferImpl*>(object);
    auto* pool = static_cast<QueryPoolImpl*>(poolObject);
    [commandBuffer.renderEncoder setVisibilityResultMode:MTLVisibilityResultModeCounting
                                                  offset:(pool->first + index) * resultSize];
}

void cmdEndQuery(CommandBufferCommon* object, QueryPoolCommon*, uint32_t)
{
    [static_cast<CommandBufferImpl*>(object)->renderEncoder setVisibilityResultMode:MTLVisibilityResultModeDisabled
                                                                             offset:0];
}

// After all earlier work (ADR 0051), from a compute encoder of its own. The
// command buffer's writeTimestampIntoHeap would need no encoder, but comes
// late when other programs use the GPU (ADR 0074). Inside a render pass the
// encoder can't end, so its timestamp follows the fragment stage instead.
void cmdWriteTimestamp(CommandBufferCommon* object, QueryPoolCommon* poolObject, uint32_t index)
{
    auto& commandBuffer = *static_cast<CommandBufferImpl*>(object);
    id<MTL4CounterHeap> heap = static_cast<QueryPoolImpl*>(poolObject)->heap;
    if (commandBuffer.renderEncoder)
    {
        [commandBuffer.renderEncoder writeTimestampWithGranularity:MTL4TimestampGranularityPrecise
                                                        afterStage:MTLRenderStageFragment
                                                          intoHeap:heap
                                                           atIndex:index];
        return;
    }
    endEncoders(commandBuffer);
    id<MTL4ComputeCommandEncoder> encoder = computeEncoder(commandBuffer);
    [encoder barrierAfterQueueStages:MTLStageAll
                        beforeStages:MTLStageBlit
                   visibilityOptions:MTL4VisibilityOptionDevice];
    // A barrier orders work, not the timestamp itself, so give it some.
    id<MTLBuffer> work = static_cast<GraphicsDeviceImpl*>(commandBuffer.device)->timestampWork;
    [encoder fillBuffer:work range:NSMakeRange(0, 4) value:0];
    [encoder writeTimestampWithGranularity:MTL4TimestampGranularityPrecise intoHeap:heap atIndex:index];
    // Without this, work after a starting timestamp can run before it.
    [encoder barrierAfterStages:MTLStageBlit beforeQueueStages:MTLStageAll visibilityOptions:MTL4VisibilityOptionNone];
    endEncoders(commandBuffer);
}

// Resolves need no barrier before them (ADR 0051), so each waits for the
// work that wrote its queries. Results land in the copy stage, which the
// caller's later barrier covers.
void cmdResolveQueries(CommandBufferCommon* object, QueryPoolCommon* poolObject, uint32_t first, uint32_t count,
                       BufferCommon* bufferObject, uint64_t offset)
{
    auto& commandBuffer = *static_cast<CommandBufferImpl*>(object);
    auto* pool = static_cast<QueryPoolImpl*>(poolObject);
    id<MTLBuffer> buffer = static_cast<BufferImpl*>(bufferObject)->buffer;
    const uint64_t size = count * resultSize;
    if (pool->type == QueryType::Occlusion)
    {
        auto& device = *static_cast<GraphicsDeviceImpl*>(commandBuffer.device);
        const uint64_t source = (pool->first + first) * resultSize;
        // Counts are written when their render pass ends.
        addBarrier(commandBuffer, BarrierSync::RenderTarget, BarrierSync::Copy, BarrierAccess::RenderTarget);
        id<MTL4ComputeCommandEncoder> encoder = computeEncoder(commandBuffer);
        [encoder copyFromBuffer:device.visibilityBuffer
                   sourceOffset:source
                       toBuffer:buffer
              destinationOffset:offset
                           size:size];
        // Passes accumulate, so the resolved range starts again at zero,
        // as Vulkan resets after each resolve (ADR 0051).
        [encoder barrierAfterEncoderStages:MTLStageBlit
                       beforeEncoderStages:MTLStageBlit
                         visibilityOptions:MTL4VisibilityOptionNone];
        [encoder fillBuffer:device.visibilityBuffer range:NSMakeRange(source, size) value:0];
        // Later render passes in this command buffer wait for the zeroing.
        addBarrier(commandBuffer, BarrierSync::Copy, BarrierSync::RenderTarget, BarrierAccess::CopyDest);
        return;
    }
    // resolveCounterHeap belongs to the command buffer and orders after
    // nothing by itself: an encoder that waits for all earlier work
    // signals the fence it waits for.
    id<MTL4ComputeCommandEncoder> encoder = computeEncoder(commandBuffer);
    [encoder barrierAfterQueueStages:MTLStageAll
                        beforeStages:MTLStageBlit
                   visibilityOptions:MTL4VisibilityOptionDevice];
    [encoder updateFence:commandBuffer.queryFence afterEncoderStages:MTLStageBlit];
    endEncoders(commandBuffer);
    MTL4BufferRange range = {buffer.gpuAddress + offset, size};
    [commandBuffer.commandBuffer resolveCounterHeap:pool->heap
                                          withRange:NSMakeRange(first, count)
                                         intoBuffer:range
                                          waitFence:commandBuffer.queryFence
                                        updateFence:nil];
}

uint64_t timestampFrequency(const CommandQueueCommon* queue)
{
    return [static_cast<GraphicsDeviceImpl*>(queue->device)->device queryTimestampFrequency];
}

// One calibration for the device, the same for every queue (as on Vulkan).
// Metal's CPU timestamp is mach absolute time in nanoseconds, which stops
// while the Mac sleeps; std::chrono::steady_clock doesn't, so the time asleep
// is added (seen 2027-01-01). Its GPU timestamp is
// in nanoseconds too, not the counter heap's ticks (queryTimestampFrequency,
// 24 MHz on an M1 Pro), so it's converted to ticks (seen 2026-12-15).
Result<TimestampCalibration> calibrateTimestamps(const CommandQueueCommon* queue)
{
    id<MTLDevice> device = static_cast<GraphicsDeviceImpl*>(queue->device)->device;
    MTLTimestamp cpu = 0;
    MTLTimestamp gpu = 0;
    [device sampleTimestamps:&cpu gpuTimestamp:&gpu];
    unsigned __int128 ticks = static_cast<unsigned __int128>(gpu) * [device queryTimestampFrequency] / 1'000'000'000u;
    const uint64_t asleep = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    return TimestampCalibration{static_cast<uint64_t>(ticks), cpu + asleep};
}

} // namespace slag::metal
