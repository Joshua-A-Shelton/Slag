// Timeline semaphores as MTLSharedEvents (ADRs 0053, 0074).

#include "metal/MetalBackend.h"

#include <dispatch/dispatch.h>

#include <cstdio>

namespace slag::metal {

Result<SemaphoreCommon*> createSemaphore(GraphicsDeviceCommon* common, const SemaphoreDesc& desc)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    auto* semaphore = device.instance->allocator.create<SemaphoreImpl>();
    if (!semaphore)
    {
        return Status::OutOfHostMemory;
    }
    semaphore->device = &device;
    semaphore->functions = device.functions;
    @autoreleasepool
    {
        semaphore->event = [device.device newSharedEvent];
        if (!semaphore->event)
        {
            device.instance->allocator.destroy(semaphore);
            return Status::OutOfDeviceMemory;
        }
        semaphore->event.signaledValue = desc.initialValue;
        if (desc.debugName && *desc.debugName)
        {
            semaphore->event.label = [NSString stringWithUTF8String:desc.debugName];
        }
    }
    return static_cast<SemaphoreCommon*>(semaphore);
}

void destroySemaphore(GraphicsDeviceCommon* common, SemaphoreCommon* object)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    auto* semaphore = static_cast<SemaphoreImpl*>(object);
    semaphore->event = nil;
    destroyObject(device.instance, semaphore);
}

uint64_t semaphoreValue(const SemaphoreCommon* object)
{
    return static_cast<const SemaphoreImpl*>(object)->event.signaledValue;
}

Result<void> signalSemaphore(SemaphoreCommon* object, uint64_t value)
{
    static_cast<SemaphoreImpl*>(object)->event.signaledValue = value;
    return {};
}

void loseDevice(GraphicsDeviceImpl& device, NSError* error)
{
    char detail[512];
    std::snprintf(detail, sizeof(detail), ": %s (%s %ld)", error.localizedDescription.UTF8String,
                  error.domain.UTF8String, static_cast<long>(error.code));
    reportDeviceLost(&device, detail);
    std::lock_guard<std::mutex> lock(device.waitLock);
    for (BlockedWait* wait = device.blockedWaits; wait; wait = wait->next)
    {
        dispatch_semaphore_signal(wait->semaphore);
    }
}

Status waitUnlessLost(GraphicsDeviceImpl& device, dispatch_semaphore_t semaphore, size_t count,
                      dispatch_time_t deadline)
{
    BlockedWait wait;
    wait.semaphore = semaphore;
    {
        std::lock_guard<std::mutex> lock(device.waitLock);
        wait.next = device.blockedWaits;
        if (wait.next)
        {
            wait.next->previous = &wait;
        }
        device.blockedWaits = &wait;
    }
    // Listed first, then checked: a loss before this is seen here, and a
    // later one signals the semaphore.
    Status status = Status::Ok;
    for (size_t taken = 0; taken < count && status == Status::Ok && !device.lost; ++taken)
    {
        status = dispatch_semaphore_wait(semaphore, deadline) == 0 ? Status::Ok : Status::Timeout;
    }
    {
        std::lock_guard<std::mutex> lock(device.waitLock);
        (wait.previous ? wait.previous->next : device.blockedWaits) = wait.next;
        if (wait.next)
        {
            wait.next->previous = wait.previous;
        }
    }
    return device.lost ? Status::DeviceLost : status;
}

// Metal can wait on one event at a time; the listener lets one wait cover
// several, for all of them or any one.
Result<void> waitSemaphores(GraphicsDeviceCommon* common, std::span<const SemaphoreValue> values, WaitMode mode,
                            uint64_t timeoutNs)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    size_t reached = 0;
    for (const SemaphoreValue& value : values)
    {
        reached += static_cast<SemaphoreImpl*>(value.semaphore)->event.signaledValue >= value.value ? 1 : 0;
    }
    size_t needed = mode == WaitMode::Any ? 1 : values.size();
    if (reached >= needed)
    {
        return {};
    }
    if (timeoutNs == 0)
    {
        return Status::Timeout;
    }
    @autoreleasepool
    {
        // Each semaphore signals once on reaching its value (at once if it
        // already has).
        dispatch_semaphore_t signalled = dispatch_semaphore_create(0);
        for (const SemaphoreValue& value : values)
        {
            [static_cast<SemaphoreImpl*>(value.semaphore)->event notifyListener:device.eventListener
                                                                        atValue:value.value
                                                                          block:^(id<MTLSharedEvent>, uint64_t) {
                                                                            dispatch_semaphore_signal(signalled);
                                                                          }];
        }
        dispatch_time_t deadline = timeoutNs == UINT64_MAX
                                       ? DISPATCH_TIME_FOREVER
                                       : dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(timeoutNs));
        return waitUnlessLost(device, signalled, needed, deadline);
    }
}

} // namespace slag::metal
