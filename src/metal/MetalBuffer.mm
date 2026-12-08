// Memory blocks and buffers (ADRs 0019, 0023, 0024, 0074). A memory block is
// a placement MTLHeap; a buffer is placed in one or gets its own allocation.

#include "metal/MetalBackend.h"

namespace slag::metal {

namespace {

// D3D12's buffer placement alignment, as on the other backends (ADR 0023).
constexpr uint64_t bufferPlacementAlignment = 65536;

uint64_t alignUp(uint64_t value, uint64_t alignment)
{
    return (value + alignment - 1) / alignment * alignment;
}

NSString* label(const char* debugName)
{
    return debugName && *debugName ? [NSString stringWithUTF8String:debugName] : nil;
}

void fillBuffer(BufferImpl& buffer, MemoryKind kind)
{
    buffer.kind = kind;
    buffer.gpuAddress = buffer.buffer.gpuAddress;
    // Mapped for the buffer's lifetime (ADR 0024); private memory has no
    // CPU address.
    buffer.mapped = kind == MemoryKind::GpuOnly ? nullptr : buffer.buffer.contents;
}

} // namespace

// Apple GPUs have unified memory: GpuOnly is private storage, which the CPU
// can't reach; the other kinds are shared storage, write-combined where the
// CPU only writes.
MTLResourceOptions resourceOptions(MemoryKind kind)
{
    MTLResourceOptions options = MTLResourceHazardTrackingModeUntracked;
    switch (kind)
    {
    case MemoryKind::GpuOnly:
        return options | MTLResourceStorageModePrivate;
    case MemoryKind::Upload:
    case MemoryKind::GpuUpload:
        return options | MTLResourceStorageModeShared | MTLResourceCPUCacheModeWriteCombined;
    case MemoryKind::Readback:
        return options | MTLResourceStorageModeShared | MTLResourceCPUCacheModeDefaultCache;
    }
    return options;
}

void addResidency(GraphicsDeviceImpl& device, id<MTLAllocation> allocation)
{
    std::lock_guard<std::mutex> lock(device.residencyLock);
    [device.residencySet addAllocation:allocation];
    [device.residencySet commit];
}

void removeResidency(GraphicsDeviceImpl& device, id<MTLAllocation> allocation)
{
    std::lock_guard<std::mutex> lock(device.residencyLock);
    [device.residencySet removeAllocation:allocation];
    [device.residencySet commit];
}

Result<MemoryBlockCommon*> createMemoryBlock(GraphicsDeviceCommon* common, const MemoryBlockDesc& desc)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    auto* block = device.instance->allocator.create<MemoryBlockImpl>();
    if (!block)
    {
        return Status::OutOfHostMemory;
    }
    block->device = &device;
    block->functions = device.functions;
    block->size = desc.size;
    block->kind = desc.kind;
    @autoreleasepool
    {
        MTLResourceOptions options = resourceOptions(desc.kind);
        MTLHeapDescriptor* heapDesc = [MTLHeapDescriptor new];
        heapDesc.type = MTLHeapTypePlacement;
        heapDesc.size = desc.size;
        heapDesc.resourceOptions = options;
        block->heap = [device.device newHeapWithDescriptor:heapDesc];
        if (!block->heap)
        {
            device.instance->allocator.destroy(block);
            return Status::OutOfDeviceMemory;
        }
        block->heap.label = label(desc.debugName);
    }
    addResidency(device, block->heap);
    return static_cast<MemoryBlockCommon*>(block);
}

void destroyMemoryBlock(GraphicsDeviceCommon* common, MemoryBlockCommon* object)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    auto* block = static_cast<MemoryBlockImpl*>(object);
    removeResidency(device, block->heap);
    block->heap = nil;
    destroyObject(device.instance, block);
}

Result<BufferCommon*> createBuffer(GraphicsDeviceCommon* common, const BufferDesc& desc)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    auto* buffer = device.instance->allocator.create<BufferImpl>();
    if (!buffer)
    {
        return Status::OutOfHostMemory;
    }
    buffer->device = &device;
    buffer->functions = device.functions;
    buffer->size = desc.size;
    auto* block = static_cast<MemoryBlockImpl*>(desc.placement.memoryBlock);
    MemoryKind kind = block ? block->kind : desc.placement.kind;
    @autoreleasepool
    {
        // The options must match the heap's when placed.
        MTLResourceOptions options = resourceOptions(kind);
        buffer->buffer = block
                             ? [block->heap newBufferWithLength:desc.size options:options offset:desc.placement.offset]
                             : [device.device newBufferWithLength:desc.size options:options];
        if (!buffer->buffer)
        {
            device.instance->allocator.destroy(buffer);
            return Status::OutOfDeviceMemory;
        }
        buffer->buffer.label = label(desc.debugName);
    }
    if (!block)
    {
        addResidency(device, buffer->buffer); // placed buffers are resident with their heap
    }
    fillBuffer(*buffer, kind);
    return static_cast<BufferCommon*>(buffer);
}

void destroyBuffer(GraphicsDeviceCommon* common, BufferCommon* object)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    auto* buffer = static_cast<BufferImpl*>(object);
    if (!buffer->buffer.heap)
    {
        removeResidency(device, buffer->buffer); // its own allocation
    }
    buffer->buffer = nil;
    destroyObject(device.instance, buffer);
}

PlacementInfo bufferPlacementInfo(const GraphicsDeviceCommon* common, const BufferDesc& desc)
{
    auto& device = *static_cast<const GraphicsDeviceImpl*>(common);
    auto* block = static_cast<const MemoryBlockCommon*>(desc.placement.memoryBlock);
    MemoryKind kind = block ? block->kind : desc.placement.kind;
    MTLSizeAndAlign required = [device.device heapBufferSizeAndAlignWithLength:desc.size options:resourceOptions(kind)];
    PlacementInfo placement;
    placement.alignment = required.align > bufferPlacementAlignment ? required.align : bufferPlacementAlignment;
    placement.size = alignUp(required.size, placement.alignment);
    return placement;
}

} // namespace slag::metal
