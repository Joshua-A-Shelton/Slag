#pragma once

// Metal 4 backend (ADR 0074): entry points (one per line in
// BackendFunctions.inl) and the backend's object types. Objective-C++ only.

#include "common/Backend.h"
#include "common/Objects.h"

#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>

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

// 64-bit counters in the visibility buffer: Apple7+ GPUs take offsets up to
// 256 KB (Metal feature set tables).
constexpr uint32_t occlusionQueryCount = 256 * 1024 / 8;

struct GraphicsDeviceImpl;

// One blocked wait, on its thread's stack.
struct BlockedWait
{
    dispatch_semaphore_t semaphore = nil;
    BlockedWait* next = nullptr;
    BlockedWait* previous = nullptr;
};

} // namespace slag::metal

// How commit feedback handlers reach the device: shutdown clears `device`
// under @synchronized, as a lost device's handlers may run after it.
@interface SlagDeviceLink : NSObject
{
@public
    slag::metal::GraphicsDeviceImpl* device;
}
@end

namespace slag::metal {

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
    // Wakes waitSemaphores when a semaphore reaches a value.
    MTLSharedEventListener* eventListener = nil;
    // Waits blocked right now. Metal may complete nothing once a device is lost,
    // so loseDevice wakes them (ADR 0054); waitLock guards the list.
    BlockedWait* blockedWaits = nullptr;
    std::mutex waitLock;
    SlagDeviceLink* link = nil;
    id<MTL4Compiler> compiler = nil; // builds every pipeline
    // Texture and typed buffer slots: one lightweight view per resource heap
    // slot, whose MTLResourceID goes in the heap entry. Nothing to release
    // when a slot is overwritten.
    id<MTLTextureViewPool> viewPool = nil;
    // Sampler slots: Metal samplers are objects, kept alive while their slot
    // holds them (id<MTLSamplerState>, bridged and retained; null if empty).
    Vector<void*> samplers;
    // Occlusion queries (ADRs 0051, 0074): a render pass takes one
    // visibility buffer, fixed before any query names a pool, so every pass
    // gets this one and each occlusion pool owns a range of its counters.
    // occlusionUsed marks the counters pools own; queryLock guards it.
    id<MTLBuffer> visibilityBuffer = nil;
    uint64_t occlusionUsed[occlusionQueryCount / 64] = {};
    std::mutex queryLock;
    // Each timestamp's encoder writes 4 bytes here (cmdWriteTimestamp);
    // nothing reads them.
    id<MTLBuffer> timestampWork = nil;
};

// Marks the device lost with Metal's error as the cause, and wakes every
// blocked wait.
void loseDevice(GraphicsDeviceImpl& device, NSError* error);
// Takes `count` signals from the semaphore: Ok, Timeout at the deadline, or
// DeviceLost once the device is lost.
Status waitUnlessLost(GraphicsDeviceImpl& device, dispatch_semaphore_t semaphore, size_t count,
                      dispatch_time_t deadline);

struct TextureImpl : TextureCommon
{
    id<MTLTexture> texture = nil; // placed in a block's heap, or its own allocation
    // A swapchain image: texture is the last acquired drawable's (nil before
    // the first acquire), owned by the layer.
    bool swapchainImage = false;
};

struct AttachmentViewImpl : AttachmentViewCommon
{
    // A texture view of exactly the view's mip and layers, in its format;
    // for 3D textures the texture (or a format view of it), whose mip and
    // depth planes the render pass picks.
    id<MTLTexture> target = nil;
};

// Vertex buffer slot N is buffer index vertexBufferBase + N; 0-2 belong to
// the shader contract (ADR 0073), so 28 slots fit Metal's 31 indices.
constexpr uint32_t vertexBufferBase = 3;

NSString* toNSString(const char* text); // null is the empty string
MTLPixelFormat toMTLPixelFormat(PixelFormat format);
MTLVertexFormat toMTLVertexFormat(PixelFormat format);
MTLCompareFunction toMTLCompareFunction(CompareOp op);
// The FormatSupport of every PixelFormat; support has pixelFormatCount entries.
void queryFormatSupport(id<MTLDevice> device, FormatSupport* support);

struct PipelineImpl : PipelineCommon
{
    id<MTLComputePipelineState> compute = nil;
    MTLSize threadsPerThreadgroup = {}; // from the .slagmetal header
    id<MTLRenderPipelineState> render = nil;
    // Metal keeps these outside the pipeline state; render encoders set
    // them when the pipeline is bound.
    id<MTLDepthStencilState> depthStencil = nil;
    MTLPrimitiveType primitiveType = MTLPrimitiveTypeTriangle;
    MTLCullMode cullMode = MTLCullModeNone;
    MTLWinding frontFace = MTLWindingClockwise;
    MTLTriangleFillMode fillMode = MTLTriangleFillModeFill;
    MTLDepthClipMode depthClipMode = MTLDepthClipModeClip;
    float depthBias = 0.0f;
    float depthBiasSlopeScale = 0.0f;
    float depthBiasClamp = 0.0f;
    bool depthBoundsTest = false; // Metal has no enable: draws without it get bounds [0, 1]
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
    // Signalled by queueWaitIdle and at each submit's start (ADR 0049);
    // MTL4CommandQueue has no wait of its own.
    id<MTLSharedEvent> idleEvent = nil;
    uint64_t idleValue = 0;
    // Reports a lost device. Each commit needs its own MTL4CommitOptions:
    // Metal calls the handler only for the first commit that uses one.
    void (^commitFeedback)(id<MTL4CommitFeedback>) = nil;
    // Commits whose handler hasn't run; shutdown waits for them, unless the
    // device is lost, when some may never run.
    dispatch_group_t pendingCommits = nil;
    // The command buffers of one submit (bridged, unretained), kept across
    // submits so they don't allocate after warm-up.
    Vector<void*> commitList;
};

// Metal stages a barrier waits for or blocks, per encoder kind.
struct PendingBarrier
{
    MTLStages before = 0;
    MTLStages after = 0;
    MTL4VisibilityOptions visibility = MTL4VisibilityOptionNone;
};

struct CommandBufferImpl : CommandBufferCommon
{
    id<MTL4CommandAllocator> allocator = nil;
    id<MTL4CommandBuffer> commandBuffer = nil;
    // buffer(0) push constants, buffer(1) root constant buffer, buffer(2)
    // heap addresses (ADR 0073). Encoders snapshot it at each draw or
    // dispatch, so one table serves the whole recording.
    id<MTL4ArgumentTable> arguments = nil;
    // Orders resolveCounterHeap after the timestamps written before it.
    id<MTLFence> queryFence = nil;
    id<MTL4ComputeCommandEncoder> computeEncoder = nil; // open, or nil
    id<MTL4RenderCommandEncoder> renderEncoder = nil;   // open inside a render pass, or nil
    PipelineImpl* pipeline = nullptr;                   // bound by bindPipeline
    PipelineImpl* encoderPipeline = nullptr;            // set on the open compute or render encoder
    // Draw state that D3D12 and Vulkan keep across render passes; Metal
    // forgets it with each render encoder, so it is set again on the next.
    float blendConstant[4] = {};
    bool blendConstantSet = false;
    uint32_t stencilReference = 0;
    // setDepthBounds' values, and those set on the open render encoder,
    // which starts with the test off ([0, 1]).
    float depthBounds[2] = {0.0f, 1.0f};
    float encoderDepthBounds[2] = {0.0f, 1.0f};
    // The index buffer goes with each indexed draw in Metal 4.
    uint64_t indexAddress = 0;
    uint64_t indexLength = 0;
    MTLIndexType indexType = MTLIndexTypeUInt32;
    // Barriers recorded while no encoder of that kind was open, applied
    // when the next one opens.
    PendingBarrier pendingCompute;
    PendingBarrier pendingRender;
    // Push constants (ADR 0003): Metal 4 has no inline data, so they are
    // copied into a ring of shared chunks when a draw or dispatch needs
    // them. Chunks are kept across reset().
    uint8_t pushData[128] = {};
    bool pushDirty = false;
    Vector<void*> pushChunks; // id<MTLBuffer>, bridged and retained
    size_t pushChunk = 0;
    uint64_t pushOffset = 0;
};

// Records an ADR 0049 barrier: on the open compute encoder, or held for the
// next encoder of each kind it blocks.
void addBarrier(CommandBufferImpl& commandBuffer, BarrierSync syncBefore, BarrierSync syncAfter,
                BarrierAccess accessBefore);
// Records the held barriers for every later encoder on the queue, in the open
// compute encoder or an empty one.
void passOnBarriers(CommandBufferImpl& commandBuffer);
// Ends the open compute or render encoder.
void endEncoders(CommandBufferImpl& commandBuffer);
// Applies the barriers held for the next render encoder.
void applyPendingRender(CommandBufferImpl& commandBuffer, id<MTL4RenderCommandEncoder> encoder);
// The open compute encoder (blit commands included), opened if needed.
id<MTL4ComputeCommandEncoder> computeEncoder(CommandBufferImpl& commandBuffer);
// One indirect draw (Metal has no multi-draw; ADR 0074).
void cmdIndirectDraw(CommandBufferImpl& commandBuffer, IndirectKind kind, uint64_t argumentAddress);
// Copies changed push constants and binds them; before each draw or dispatch.
Status flushPushConstants(CommandBufferImpl& commandBuffer);

struct QueryPoolImpl : QueryPoolCommon
{
    id<MTL4CounterHeap> heap = nil; // timestamps
    uint32_t first = 0;             // occlusion: the pool's first counter in the visibility buffer
};

// sRGB views of drawable textures, kept per texture: the layer reuses a
// small pool of drawables, so nothing is created after warm-up.
constexpr uint32_t srgbCacheSize = 4;

struct SwapchainImpl : SwapchainCommon
{
    CAMetalLayer* layer = nil;
    id<CAMetalDrawable> drawable = nil; // acquired, not yet presented
    uint32_t nextImage = 0;
    id<MTLTexture> cachedTextures[srgbCacheSize] = {};
    id<MTLTexture> cachedSrgbViews[srgbCacheSize] = {};
    uint32_t nextCacheEntry = 0;
    // Frame latency (ADR 0057): presented handlers signal the semaphore once
    // per present; waitForNextFrame counts what it has taken from it.
    dispatch_semaphore_t presented = nil;
    uint64_t presentCount = 0;
    uint64_t presentedSeen = 0;
    uint32_t maxFrameLatency = 1;
};

// Before a submit's commit: waits on the queue for the drawables of the
// swapchains it lists (ADR 0057).
void waitForDrawables(CommandQueueImpl& queue, std::span<Swapchain* const> swapchains);

struct SemaphoreImpl : SemaphoreCommon
{
    id<MTLSharedEvent> event = nil;
};

} // namespace slag::metal
