#pragma once

// Opt-in Metal interop (ADRs 0071, 0074): the native objects behind Slag's.
// Objective-C++ only; includes Metal/Metal.h, so no other public header may
// include this one. Metal has no instance object, so there is no
// native(Instance*).
//
// The native objects stay Slag's: don't release or relabel them. A buffer or
// texture gets new ones when a defragmentation pass moves it (ADR 0062). A
// swapchain texture's MTLTexture is the last acquired drawable's, so it can
// change on every acquire (ADR 0074).
//
// Members are __unsafe_unretained, so the structs are the same with and
// without ARC: retain what you keep beyond the Slag object's lifetime.
//
// Native commands between Slag calls: outside a render pass,
// native(commandBuffer) ends Slag's open compute encoder, so open your own
// encoders on the command buffer and end them before the next Slag call.
// Inside one, record into the returned render encoder; Slag then assumes its
// argument table (push constants, root constant buffer, heaps) is still set
// on it, and sets everything else again. Slag's barriers apply to the next
// encoder Slag opens; native encoders make their own.

#if !defined(__OBJC__)
#error "slag/native/Metal.h is Objective-C++ only"
#endif

#include <slag/Slag.h>

#import <Metal/Metal.h>

@class CAMetalLayer;
@protocol CAMetalDrawable;

namespace slag::metal {

struct NativeDevice
{
    __unsafe_unretained id<MTLDevice> device = nil;
    // The descriptor heaps: GPU buffers of 8-byte entries (ADR 0073).
    __unsafe_unretained id<MTLBuffer> resourceHeap = nil; // nil until initialized
    __unsafe_unretained id<MTLBuffer> samplerHeap = nil;
    // Every Slag allocation is in it; attach it to your own queues, but don't
    // change it.
    __unsafe_unretained id<MTLResidencySet> residencySet = nil;
};

struct NativeCommandBuffer
{
    __unsafe_unretained id<MTL4CommandBuffer> commandBuffer = nil;
    __unsafe_unretained id<MTL4RenderCommandEncoder> renderEncoder = nil; // inside a render pass, else nil
};

struct NativePipeline
{
    __unsafe_unretained id<MTLRenderPipelineState> render = nil;   // graphics pipelines
    __unsafe_unretained id<MTLComputePipelineState> compute = nil; // compute pipelines
    __unsafe_unretained id<MTLDepthStencilState> depthStencil = nil;
};

struct NativeQueryPool
{
    __unsafe_unretained id<MTL4CounterHeap> heap = nil; // timestamp pools
    // Occlusion pools: the device's visibility buffer, which every render
    // pass uses, and the byte offset of the pool's first 64-bit counter.
    __unsafe_unretained id<MTLBuffer> visibilityBuffer = nil;
    uint64_t visibilityOffset = 0;
};

struct NativeSwapchain
{
    __unsafe_unretained CAMetalLayer* layer = nil;
    __unsafe_unretained id<CAMetalDrawable> drawable = nil; // acquired and not yet presented, else nil
};

NativeDevice native(GraphicsDevice* device);
id<MTL4CommandQueue> native(CommandQueue* queue);
NativeCommandBuffer native(CommandBuffer* commandBuffer);
id<MTLHeap> native(MemoryBlock* memoryBlock);
id<MTLBuffer> native(Buffer* buffer);
id<MTLTexture> native(Texture* texture);
id<MTLTexture> native(AttachmentView* view); // the render target (a 3D view's texture)
NativePipeline native(Pipeline* pipeline);
NativeQueryPool native(QueryPool* pool);
id<MTLSharedEvent> native(Semaphore* semaphore);
NativeSwapchain native(Swapchain* swapchain);

} // namespace slag::metal
