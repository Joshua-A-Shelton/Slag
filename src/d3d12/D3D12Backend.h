#pragma once

// D3D12 backend: entry points (one per line in BackendFunctions.inl) and the
// backend's object types.

#include "common/Backend.h"
#include "common/Logging.h"
#include "common/Objects.h"

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

// The Agility SDK's d3d12.h comes first on the include path (SlagDependencies.cmake).
#include <d3d12.h>
#include <d3d12sdklayers.h>
#include <dxgi1_6.h>

#include <slag/Limits.h>

#include <atomic>
#include <cstdint>
#include <mutex>

namespace slag {

const BackendInfo* slagBackend_d3d12();

} // namespace slag

namespace slag::d3d12 {

#define SLAG_BACKEND_FN(ReturnType, name, parameters) ReturnType name parameters;
#include "common/BackendFunctions.inl"
#undef SLAG_BACKEND_FN

template <class T>
void release(T*& object)
{
    if (object)
    {
        object->Release();
        object = nullptr;
    }
}

struct InstanceImpl : InstanceCommon
{
    IDXGIFactory6* factory = nullptr;
    bool debugLayer = false;
};

// One shader-visible descriptor heap (ADR 0029).
struct DescriptorHeap
{
    ID3D12DescriptorHeap* heap = nullptr;
    D3D12_CPU_DESCRIPTOR_HANDLE cpuStart = {};
    uint32_t increment = 0; // bytes per slot
    uint32_t slots = 0;
};

// CPU-only RTV or DSV descriptors for attachment views (ADR 0035), handed out
// in groups (DSVs: one per read-only variant). Thread-safe.
struct CpuDescriptorPool
{
    D3D12_DESCRIPTOR_HEAP_TYPE type = D3D12_DESCRIPTOR_HEAP_TYPE_RTV;
    uint32_t groupSize = 1;
    uint32_t increment = 0;
    Vector<ID3D12DescriptorHeap*> heaps;
    Vector<SIZE_T> freeGroups;
    std::mutex lock;
};

struct GraphicsDeviceImpl : GraphicsDeviceCommon
{
    IDXGIAdapter4* adapter = nullptr;

    // Valid while initialized.
    ID3D12Device12* device = nullptr;
    ID3D12InfoQueue1* infoQueue = nullptr;
    DWORD messageCookie = 0;
    // D3D12 completes every fence when it removes the device, so this event
    // is set then, for waits on something other than a fence.
    ID3D12Fence* lostFence = nullptr;
    HANDLE lostEvent = nullptr;
    ID3D12RootSignature* rootSignature = nullptr; // the fixed layout (ADR 0003)
    DescriptorHeap resourceHeap;
    DescriptorHeap samplerHeap;
    CpuDescriptorPool rtvPool;
    CpuDescriptorPool dsvPool;
    // The pipeline cache (ADR 0043): a pipeline library over a copy of the
    // caller's blob, which must outlive it. Calls on it take the lock.
    ID3D12PipelineLibrary1* pipelineLibrary = nullptr;
    Vector<uint8_t> pipelineLibraryBlob;
    std::mutex pipelineLibraryLock;
    // ExecuteIndirect signatures, indexed by IndirectKind (ADR 0047).
    ID3D12CommandSignature* commandSignatures[3] = {};
#ifdef SLAG_VALIDATION
    // Poison descriptors' resources (ADRs 0016, 0031): a buffer, and textures
    // per format class (float, uint, sint), use (sampled, writable), and
    // shape (1D, 2D array of 6, 3D).
    ID3D12Resource* poisonBuffer = nullptr;
    ID3D12Resource* poisonTextures[3][2][3] = {};
#endif
};

#ifdef SLAG_VALIDATION
// D3D12Poison.cpp: created at initialize, released at shutdown.
void createPoison(GraphicsDeviceImpl& device);
void destroyPoison(GraphicsDeviceImpl& device);
#endif

struct CommandQueueImpl : CommandQueueCommon
{
    ID3D12CommandQueue* queue = nullptr;
    // For queueWaitIdle.
    ID3D12Fence* idleFence = nullptr;
    std::atomic<uint64_t> idleValue = 0;
    // Reused by submit, so submitting doesn't allocate after warm-up.
    Vector<ID3D12CommandList*> commandLists;
};

struct PipelineImpl : PipelineCommon
{
    ID3D12PipelineState* pipeline = nullptr;
    D3D_PRIMITIVE_TOPOLOGY topology = D3D_PRIMITIVE_TOPOLOGY_UNDEFINED; // set at bind (ADR 0042)
};

struct CommandBufferImpl : CommandBufferCommon
{
    ID3D12CommandAllocator* allocator = nullptr;
    ID3D12GraphicsCommandList7* list = nullptr;
    D3D12_COMMAND_LIST_TYPE type = D3D12_COMMAND_LIST_TYPE_DIRECT;
    // Reused by barrier.
    Vector<D3D12_GLOBAL_BARRIER> globalBarriers;
    Vector<D3D12_BUFFER_BARRIER> bufferBarriers;
    Vector<D3D12_TEXTURE_BARRIER> textureBarriers;
};

struct MemoryBlockImpl : MemoryBlockCommon
{
    ID3D12Heap* heap = nullptr;
};

struct BufferImpl : BufferCommon
{
    ID3D12Resource* resource = nullptr; // committed, or placed in a memory block
};

struct TextureImpl : TextureCommon
{
    ID3D12Resource* resource = nullptr; // committed, placed, or a swapchain buffer
    uint32_t planeCount = 1;            // 2 for depth/stencil formats
};

struct SwapchainImpl : SwapchainCommon
{
    IDXGISwapChain4* swapchain = nullptr;
    HWND window = nullptr;
    HANDLE frameLatencyWaitable = nullptr;
    // Frame pacing as Vulkan's present_wait (ADR 0057's amendment): the
    // frames allowed in flight (1 by default, as on Vulkan), the swapchain's
    // present count after the last present, and the window's output, for
    // vertical blanks (found again now and then: the window moves).
    uint32_t maxFrameLatency = 1;
    UINT presented = 0;
    IDXGIOutput* output = nullptr;
    uint32_t outputUses = 0;
    bool tearing = false; // DXGI_FEATURE_PRESENT_ALLOW_TEARING
    UINT flags = 0;       // DXGI_SWAP_CHAIN_FLAG_*, kept for ResizeBuffers
};

// The DSV group holds the variants in this order (ADR 0035).
enum DsvVariant : uint32_t
{
    DsvWritable = 0,
    DsvReadOnlyDepth = 1,
    DsvReadOnlyStencil = 2,
    DsvReadOnly = 3,
    DsvVariantCount = 4,
};

struct AttachmentViewImpl : AttachmentViewCommon
{
    D3D12_CPU_DESCRIPTOR_HANDLE handle = {}; // RTV, or the first DSV variant
    bool depthStencil = false;
};

struct QueryPoolImpl : QueryPoolCommon
{
    ID3D12QueryHeap* heap = nullptr;
};

struct SemaphoreImpl : SemaphoreCommon
{
    ID3D12Fence* fence = nullptr;
};

inline InstanceImpl& instanceOf(const GraphicsDeviceImpl& device)
{
    return *static_cast<InstanceImpl*>(device.instance);
}

inline D3D12_COMMAND_LIST_TYPE listType(CommandQueueType type)
{
    switch (type)
    {
    case CommandQueueType::Graphics:
        return D3D12_COMMAND_LIST_TYPE_DIRECT;
    case CommandQueueType::Compute:
        return D3D12_COMMAND_LIST_TYPE_COMPUTE;
    case CommandQueueType::Copy:
        return D3D12_COMMAND_LIST_TYPE_COPY;
    }
    return D3D12_COMMAND_LIST_TYPE_DIRECT;
}

void initPool(GraphicsDeviceImpl& device, CpuDescriptorPool& pool, D3D12_DESCRIPTOR_HEAP_TYPE type, uint32_t groupSize);
void destroyPool(CpuDescriptorPool& pool);
// Ok with the group's first handle.
Status allocateGroup(GraphicsDeviceImpl& device, CpuDescriptorPool& pool, D3D12_CPU_DESCRIPTOR_HANDLE& handle);
void freeGroup(CpuDescriptorPool& pool, D3D12_CPU_DESCRIPTOR_HANDLE handle);

D3D12_COMPARISON_FUNC toComparisonFunc(CompareOp op);

// DeviceLost, marking the device lost, if D3D12 has removed it for any
// reason; otherwise Ok.
Status removedStatus(GraphicsDeviceImpl& device);
// HRESULT to Status; marks the device lost on removal.
Status toStatus(GraphicsDeviceImpl& device, HRESULT result);
// ADR 0049's layout mapping, for barriers Slag records itself.
D3D12_BARRIER_LAYOUT barrierLayout(TextureLayout layout);

void setObjectName(ID3D12Object* object, const char* name);

// Turns DRED on, process-wide, before devices are created (ADR 0014).
void enableDred(const MessageSink& sink);

// UTF-16 to UTF-8; empty if it doesn't fit.
void toUtf8(const wchar_t* text, char* out, size_t outSize);

} // namespace slag::d3d12
