#pragma once

// Metal 4 backend (ADR 0074): entry points (one per line in
// BackendFunctions.inl) and the backend's object types. Objective-C++ only.

#include "common/Backend.h"
#include "common/Objects.h"

#import <Metal/Metal.h>

#include <mutex>

namespace slag {

const BackendInfo* slagBackend_metal();

} // namespace slag

namespace slag::metal {

#define SLAG_BACKEND_FN(ReturnType, name, parameters) ReturnType name parameters;
#include "common/BackendFunctions.inl"
#undef SLAG_BACKEND_FN

struct InstanceImpl : InstanceCommon
{};

// Objective-C members are released by ARC when the object is destroyed.
struct GraphicsDeviceImpl : GraphicsDeviceCommon
{
    id<MTLDevice> device = nil;
    // Both heaps are GPU buffers of 8-byte entries that shaders index through
    // slag.slang; heapAddresses holds their two GPU addresses, bound at
    // buffer(2) (ADRs 0073, 0074).
    id<MTLBuffer> resourceHeap = nil;
    id<MTLBuffer> samplerHeap = nil;
    id<MTLBuffer> heapAddresses = nil;
    // Metal 4 makes nothing resident by itself. Every allocation goes into
    // this one set, attached to every queue, so all of them stay resident as
    // on D3D12 and Vulkan.
    id<MTLResidencySet> residencySet = nil;
    std::mutex residencyLock; // the set isn't thread-safe; create/destroy are (ADR 0068)
};

// Adds or removes a memory block's heap or a dedicated resource, and commits.
void addResidency(GraphicsDeviceImpl& device, id<MTLAllocation> allocation);
void removeResidency(GraphicsDeviceImpl& device, id<MTLAllocation> allocation);

// Storage and CPU cache modes for a memory kind; hazard tracking is off, as
// Metal 4 never tracks hazards.
MTLResourceOptions resourceOptions(MemoryKind kind);

struct MemoryBlockImpl : MemoryBlockCommon
{
    id<MTLHeap> heap = nil; // a placement heap
};

struct BufferImpl : BufferCommon
{
    id<MTLBuffer> buffer = nil; // placed in a block's heap, or its own allocation
};

struct CommandQueueImpl : CommandQueueCommon
{
    id<MTL4CommandQueue> queue = nil;
    // Signalled by queueWaitIdle; MTL4CommandQueue has no wait of its own.
    id<MTLSharedEvent> idleEvent = nil;
    uint64_t idleValue = 0;
};

} // namespace slag::metal
