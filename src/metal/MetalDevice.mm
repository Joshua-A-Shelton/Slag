// Device initialization (ADR 0074): queues, the descriptor heaps and the
// residency set.

#include "common/Logging.h"
#include "metal/MetalBackend.h"

@implementation SlagDeviceLink
@end

namespace slag::metal {

namespace {

// One heap entry: a texture's or sampler's gpuResourceID, or a buffer's GPU
// address (ADR 0073).
constexpr uint64_t heapEntrySize = 8;

const char* const queueNames[3] = {"graphics", "compute", "copy"};

// The CPU only writes heap entries, so write-combined memory suits them.
id<MTLBuffer> newSharedBuffer(id<MTLDevice> device, uint64_t size, NSString* label)
{
    id<MTLBuffer> buffer =
        [device newBufferWithLength:size options:MTLResourceStorageModeShared | MTLResourceCPUCacheModeWriteCombined];
    buffer.label = label;
    return buffer;
}

void destroyQueues(GraphicsDeviceImpl& device)
{
    // The handlers still to come use the device, so wait for them. Once it's
    // lost some may never run; cutting the link makes late ones harmless.
    for (Vector<CommandQueue*>& queues : device.queues)
    {
        for (CommandQueue* object : queues)
        {
            auto* queue = static_cast<CommandQueueImpl*>(object);
            if (queue->pendingCommits && dispatch_group_wait(queue->pendingCommits, DISPATCH_TIME_NOW) != 0)
            {
                dispatch_semaphore_t done = dispatch_semaphore_create(0);
                dispatch_group_notify(queue->pendingCommits, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                  dispatch_semaphore_signal(done);
                });
                (void)waitUnlessLost(device, done, 1, DISPATCH_TIME_FOREVER);
            }
        }
    }
    if (device.link)
    {
        @synchronized(device.link)
        {
            device.link->device = nullptr;
        }
        device.link = nil;
    }
    for (Vector<CommandQueue*>& queues : device.queues)
    {
        for (CommandQueue* object : queues)
        {
            device.instance->allocator.destroy(static_cast<CommandQueueImpl*>(object));
        }
        queues.clear();
    }
}

} // namespace

Result<void> initializeDevice(GraphicsDeviceCommon* common, const GraphicsDeviceInitDesc& desc)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    InstanceCommon& instance = *device.instance;
    @autoreleasepool
    {
        // No pipeline cache on Metal (ADR 0074): MTL4Archive only loads from
        // files, and macOS caches compiled shaders per app by itself.
        if (!desc.pipelineCacheData.empty())
        {
            logMessage(messageSink(&instance), MessageSeverity::Info, MessageSource::Slag,
                       "slag: GraphicsDevice::initialize: Metal has no pipeline cache; the data is ignored");
        }

        NSError* error = nil;
        MTLResidencySetDescriptor* residencyDesc = [MTLResidencySetDescriptor new];
        residencyDesc.label = @"slag residency set";
        device.residencySet = [device.device newResidencySetWithDescriptor:residencyDesc error:&error];
        if (!device.residencySet)
        {
            logMessage(messageSink(&instance), MessageSeverity::Error, MessageSource::Slag,
                       "slag: GraphicsDevice::initialize: residency set creation failed: %s",
                       error.localizedDescription.UTF8String);
            shutdownDevice(&device);
            return Status::OutOfDeviceMemory;
        }

        // Descriptor heaps (ADR 0029): user slots only; Metal reserves nothing.
        device.resourceHeap =
            newSharedBuffer(device.device, uint64_t(desc.resourceHeapSize) * heapEntrySize, @"slag resource heap");
        device.samplerHeap =
            newSharedBuffer(device.device, uint64_t(desc.samplerHeapSize) * heapEntrySize, @"slag sampler heap");
        device.heapAddresses = newSharedBuffer(device.device, 2 * sizeof(uint64_t), @"slag heap addresses");
        // Occlusion counters: zeroed here and by each pool's creation and
        // resolve, since render passes accumulate into them (ADR 0074).
        device.visibilityBuffer = [device.device newBufferWithLength:uint64_t(occlusionQueryCount) * sizeof(uint64_t)
                                                             options:MTLResourceStorageModeShared];
        device.visibilityBuffer.label = @"slag occlusion queries";
        device.timestampWork = [device.device newBufferWithLength:4 options:MTLResourceStorageModePrivate];
        device.timestampWork.label = @"slag timestamps";
        if (!device.resourceHeap || !device.samplerHeap || !device.heapAddresses || !device.visibilityBuffer ||
            !device.timestampWork)
        {
            shutdownDevice(&device);
            return Status::OutOfDeviceMemory;
        }
        // SlagMetalHeaps in slag.slang: { resources, samplers }.
        auto* addresses = static_cast<uint64_t*>(device.heapAddresses.contents);
        addresses[0] = device.resourceHeap.gpuAddress;
        addresses[1] = device.samplerHeap.gpuAddress;
        // Texture and typed buffer views, one per resource slot.
        MTLResourceViewPoolDescriptor* poolDesc = [MTLResourceViewPoolDescriptor new];
        poolDesc.resourceViewCount = desc.resourceHeapSize;
        poolDesc.label = @"slag texture views";
        device.viewPool = [device.device newTextureViewPoolWithDescriptor:poolDesc error:&error];
        device.samplers = Vector<void*>(&instance.allocator);
        bool samplers = device.samplers.reserve(desc.samplerHeapSize);
        for (uint32_t i = 0; samplers && i < desc.samplerHeapSize; ++i)
        {
            samplers = device.samplers.pushBack(nullptr); // within the reserved capacity
        }
        if (!device.viewPool || !samplers)
        {
            logMessage(messageSink(&instance), MessageSeverity::Error, MessageSource::Slag,
                       "slag: GraphicsDevice::initialize: creating the descriptor views failed: %s",
                       error ? error.localizedDescription.UTF8String : "out of host memory");
            shutdownDevice(&device);
            return samplers ? Status::OutOfDeviceMemory : Status::OutOfHostMemory;
        }

        [device.residencySet addAllocation:device.resourceHeap];
        [device.residencySet addAllocation:device.samplerHeap];
        [device.residencySet addAllocation:device.heapAddresses];
        [device.residencySet addAllocation:device.visibilityBuffer];
        [device.residencySet addAllocation:device.timestampWork];
        [device.residencySet commit];
        [device.residencySet requestResidency];

        device.eventListener = [[MTLSharedEventListener alloc] init];
        device.compiler = [device.device newCompilerWithDescriptor:[MTL4CompilerDescriptor new] error:&error];
        if (!device.compiler)
        {
            logMessage(messageSink(&instance), MessageSeverity::Error, MessageSource::Slag,
                       "slag: GraphicsDevice::initialize: creating the pipeline compiler failed: %s",
                       error.localizedDescription.UTF8String);
            shutdownDevice(&device);
            return Status::OutOfDeviceMemory;
        }

        device.link = [SlagDeviceLink new];
        device.link->device = &device;

        // Queues (ADRs 0009, 0054). Every Metal queue runs any kind of work, so
        // each Slag queue gets its own; nothing is shared or locked.
        const uint32_t requested[3] = {desc.graphicsQueueCount, desc.computeQueueCount, desc.copyQueueCount};
        for (size_t type = 0; type < 3; ++type)
        {
            for (uint32_t i = 0; i < requested[type]; ++i)
            {
                auto* queue = instance.allocator.create<CommandQueueImpl>();
                if (!queue || !device.queues[type].pushBack(queue))
                {
                    instance.allocator.destroy(queue);
                    shutdownDevice(&device);
                    return Status::OutOfHostMemory;
                }
                queue->device = &device;
                queue->functions = device.functions;
                queue->type = static_cast<CommandQueueType>(type);
                queue->commitList = Vector<void*>(&instance.allocator);
                // Any command buffer error stops the device, as D3D12 device
                // removal does (ADR 0054).
                SlagDeviceLink* link = device.link;
                dispatch_group_t pending = dispatch_group_create();
                queue->pendingCommits = pending;
                queue->commitFeedback = ^(id<MTL4CommitFeedback> feedback) {
                  if (feedback.error)
                  {
                      @synchronized(link)
                      {
                          if (link->device)
                          {
                              loseDevice(*link->device, feedback.error);
                          }
                      }
                  }
                  dispatch_group_leave(pending);
                };
                MTL4CommandQueueDescriptor* queueDesc = [MTL4CommandQueueDescriptor new];
                queueDesc.label = [NSString stringWithFormat:@"slag %s queue %u", queueNames[type], i];
                queue->queue = [device.device newMTL4CommandQueueWithDescriptor:queueDesc error:&error];
                queue->idleEvent = [device.device newSharedEvent];
                if (!queue->queue || !queue->idleEvent)
                {
                    logMessage(messageSink(&instance), MessageSeverity::Error, MessageSource::Slag,
                               "slag: GraphicsDevice::initialize: creating the %s queue failed: %s", queueNames[type],
                               error ? error.localizedDescription.UTF8String : "no event");
                    shutdownDevice(&device);
                    return Status::OutOfDeviceMemory;
                }
                [queue->queue addResidencySet:device.residencySet];
            }
        }
    }
    return {};
}

void shutdownDevice(GraphicsDeviceCommon* common)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    // Like the other backends, wait for the queues before releasing anything
    // they may still use.
    (void)deviceWaitIdle(&device);
    destroyQueues(device);
    for (void*& sampler : device.samplers)
    {
        if (sampler)
        {
            CFRelease(sampler);
            sampler = nullptr;
        }
    }
    device.viewPool = nil;
    device.heapAddresses = nil;
    device.visibilityBuffer = nil;
    device.timestampWork = nil;
    device.samplerHeap = nil;
    device.resourceHeap = nil;
    device.residencySet = nil;
    device.eventListener = nil;
    device.compiler = nil;
}

MemoryBudget memoryBudget(const GraphicsDeviceCommon* common)
{
    // Unified memory: everything is shared; the working set Metal recommends
    // is the budget.
    auto& device = *static_cast<const GraphicsDeviceImpl*>(common);
    MemoryBudget result;
    result.shared.budgetBytes = device.device.recommendedMaxWorkingSetSize;
    result.shared.usageBytes = device.device.currentAllocatedSize;
    return result;
}

Result<void> deviceWaitIdle(GraphicsDeviceCommon* common)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    for (Vector<CommandQueue*>& queues : device.queues)
    {
        for (CommandQueue* queue : queues)
        {
            Result<void> result = queueWaitIdle(static_cast<CommandQueueImpl*>(queue));
            if (!result)
            {
                return result;
            }
        }
    }
    return {};
}

// The event is signalled after everything submitted so far.
Result<void> queueWaitIdle(CommandQueueCommon* common)
{
    auto* queue = static_cast<CommandQueueImpl*>(common);
    if (!queue->queue)
    {
        return {}; // a queue whose creation failed during initialize
    }
    auto& device = *static_cast<GraphicsDeviceImpl*>(queue->device);
    if (device.lost)
    {
        return Status::DeviceLost; // shutdown comes here with the device lost
    }
    uint64_t value = ++queue->idleValue;
    [queue->queue signalEvent:queue->idleEvent value:value];
    dispatch_semaphore_t idle = dispatch_semaphore_create(0);
    [queue->idleEvent notifyListener:device.eventListener
                             atValue:value
                               block:^(id<MTLSharedEvent>, uint64_t) {
                                 dispatch_semaphore_signal(idle);
                               }];
    return waitUnlessLost(device, idle, 1, DISPATCH_TIME_FOREVER);
}

} // namespace slag::metal
