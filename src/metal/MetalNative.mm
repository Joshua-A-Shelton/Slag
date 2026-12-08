// Native interop accessors (ADRs 0071, 0074).

#include "metal/MetalBackend.h"

#include <slag/native/Metal.h>

namespace slag::metal {

namespace {

// Validation reports an object from another backend; the accessor then
// returns empty handles.
bool ours([[maybe_unused]] const InstanceCommon* instance, const BackendFunctions* functions,
          [[maybe_unused]] const char* type)
{
    bool metal = functions == slagBackend_metal()->functions;
    SLAG_VALIDATE(instance, metal, "slag::metal::native", "the %s belongs to another backend", type);
    return metal;
}

template <class Impl, class Public>
Impl* impl(Public* object, const char* type)
{
    auto* common = static_cast<Impl*>(object);
    return common && ours(common->device->instance, common->functions, type) ? common : nullptr;
}

} // namespace

NativeDevice native(GraphicsDevice* device)
{
    auto* object = static_cast<GraphicsDeviceImpl*>(device);
    if (!object || !ours(object->instance, object->functions, "device"))
    {
        return {};
    }
    return {object->device, object->resourceHeap, object->samplerHeap, object->residencySet};
}

id<MTL4CommandQueue> native(CommandQueue* queue)
{
    CommandQueueImpl* object = impl<CommandQueueImpl>(queue, "queue");
    return object ? object->queue : nil;
}

// Outside a render pass, the open compute encoder ends so the caller can
// open their own; Slag opens a new one when it next needs one.
NativeCommandBuffer native(CommandBuffer* commandBuffer)
{
    CommandBufferImpl* object = impl<CommandBufferImpl>(commandBuffer, "command buffer");
    if (!object)
    {
        return {};
    }
    if (!object->renderEncoder)
    {
        endEncoders(*object);
    }
    return {object->commandBuffer, object->renderEncoder};
}

id<MTLHeap> native(MemoryBlock* memoryBlock)
{
    MemoryBlockImpl* object = impl<MemoryBlockImpl>(memoryBlock, "memory block");
    return object ? object->heap : nil;
}

id<MTLBuffer> native(Buffer* buffer)
{
    BufferImpl* object = impl<BufferImpl>(buffer, "buffer");
    return object ? object->buffer : nil;
}

id<MTLTexture> native(Texture* texture)
{
    TextureImpl* object = impl<TextureImpl>(texture, "texture");
    return object ? object->texture : nil;
}

id<MTLTexture> native(AttachmentView* view)
{
    AttachmentViewImpl* object = impl<AttachmentViewImpl>(view, "attachment view");
    return object ? object->target : nil;
}

NativePipeline native(Pipeline* pipeline)
{
    PipelineImpl* object = impl<PipelineImpl>(pipeline, "pipeline");
    if (!object)
    {
        return {};
    }
    return {object->render, object->compute, object->depthStencil};
}

NativeQueryPool native(QueryPool* pool)
{
    QueryPoolImpl* object = impl<QueryPoolImpl>(pool, "query pool");
    if (!object)
    {
        return {};
    }
    if (object->type == QueryType::Occlusion)
    {
        return {nil, static_cast<GraphicsDeviceImpl*>(object->device)->visibilityBuffer,
                uint64_t(object->first) * sizeof(uint64_t)};
    }
    return {object->heap, nil, 0};
}

id<MTLSharedEvent> native(Semaphore* semaphore)
{
    SemaphoreImpl* object = impl<SemaphoreImpl>(semaphore, "semaphore");
    return object ? object->event : nil;
}

NativeSwapchain native(Swapchain* swapchain)
{
    SwapchainImpl* object = impl<SwapchainImpl>(swapchain, "swapchain");
    if (!object)
    {
        return {};
    }
    return {object->layer, object->drawable};
}

} // namespace slag::metal
