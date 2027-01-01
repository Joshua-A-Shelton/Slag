// Render passes, draw state, draws and resolves (ADRs 0046, 0047, 0048,
// 0074). Each render pass is one MTL4RenderCommandEncoder; split passes use
// Metal's suspending and resuming encoders.

#include "common/Formats.h"
#include "common/Logging.h"
#include "metal/MetalBackend.h"

#include <slag/Limits.h>

namespace slag::metal {

namespace {

constexpr MTLRenderStages drawStages = MTLRenderStageVertex | MTLRenderStageFragment;

MTLLoadAction toLoadAction(LoadOp op)
{
    switch (op)
    {
    case LoadOp::Load:
        return MTLLoadActionLoad;
    case LoadOp::Clear:
        return MTLLoadActionClear;
    case LoadOp::Discard:
        return MTLLoadActionDontCare;
    }
    return MTLLoadActionLoad;
}

MTLStoreAction toStoreAction(StoreOp op)
{
    return op == StoreOp::Store ? MTLStoreActionStore : MTLStoreActionDontCare;
}

// Attachment views of 3D textures render to depth planes; every other view
// is a texture view of exactly its mip and layers (MetalTexture.mm).
void setTarget(MTLRenderPassAttachmentDescriptor* attachment, const AttachmentViewCommon& common)
{
    const auto& view = static_cast<const AttachmentViewImpl&>(common);
    attachment.texture = view.target;
    if (view.texture->type == TextureType::Texture3D)
    {
        attachment.level = view.mip;
        attachment.depthPlane = view.baseLayer;
    }
}

uint32_t indexSize(MTLIndexType type)
{
    return type == MTLIndexTypeUInt16 ? 2 : 4;
}

// A new render encoder: the shader contract's argument table, the barriers
// held for it, the full render area, and the state D3D12 and Vulkan keep
// across passes.
void startEncoder(CommandBufferImpl& commandBuffer, id<MTL4RenderCommandEncoder> encoder, uint32_t width,
                  uint32_t height)
{
    commandBuffer.renderEncoder = encoder;
    commandBuffer.encoderPipeline = nullptr;
    [encoder setArgumentTable:commandBuffer.arguments atStages:drawStages];
    applyPendingRender(commandBuffer, encoder);
    [encoder setViewport:(MTLViewport){0.0, 0.0, double(width), double(height), 0.0, 1.0}];
    [encoder setScissorRect:(MTLScissorRect){0, 0, width, height}];
    if (commandBuffer.blendConstantSet)
    {
        const float* c = commandBuffer.blendConstant;
        [encoder setBlendColorRed:c[0] green:c[1] blue:c[2] alpha:c[3]];
    }
    [encoder setStencilReferenceValue:commandBuffer.stencilReference];
    commandBuffer.encoderDepthBounds[0] = 0.0f;
    commandBuffer.encoderDepthBounds[1] = 1.0f;
}

constexpr float fullDepthRange[2] = {0.0f, 1.0f};

// The render encoder, with the bound pipeline and push constants set.
id<MTL4RenderCommandEncoder> prepareDraw(CommandBufferImpl& commandBuffer)
{
    id<MTL4RenderCommandEncoder> encoder = commandBuffer.renderEncoder;
    PipelineImpl* pipeline = commandBuffer.pipeline;
    if (commandBuffer.encoderPipeline != pipeline)
    {
        // Metal keeps rasterizer and depth/stencil state outside the
        // pipeline state (MetalPipeline.mm).
        [encoder setRenderPipelineState:pipeline->render];
        [encoder setDepthStencilState:pipeline->depthStencil];
        [encoder setCullMode:pipeline->cullMode];
        [encoder setFrontFacingWinding:pipeline->frontFace];
        [encoder setTriangleFillMode:pipeline->fillMode];
        [encoder setDepthClipMode:pipeline->depthClipMode];
        [encoder setDepthBias:pipeline->depthBias
                   slopeScale:pipeline->depthBiasSlopeScale
                        clamp:pipeline->depthBiasClamp];
        commandBuffer.encoderPipeline = pipeline;
    }
    // The depth bounds test (Apple10): encoder state that is off at [0, 1],
    // so pipelines without the test get those bounds (ADR 0074).
    const float* bounds = pipeline->depthBoundsTest ? commandBuffer.depthBounds : fullDepthRange;
    if (bounds[0] != commandBuffer.encoderDepthBounds[0] || bounds[1] != commandBuffer.encoderDepthBounds[1])
    {
        [encoder setDepthTestMinBound:bounds[0] maxBound:bounds[1]];
        commandBuffer.encoderDepthBounds[0] = bounds[0];
        commandBuffer.encoderDepthBounds[1] = bounds[1];
    }
    if (flushPushConstants(commandBuffer) != Status::Ok)
    {
        logMessage(messageSink(commandBuffer.device->instance), MessageSeverity::Error, MessageSource::Slag,
                   "slag: CommandBuffer: out of memory for push constants; the draw reads stale ones");
    }
    return encoder;
}

} // namespace

void cmdBeginRendering(CommandBufferCommon* object, const RenderingDesc& desc, uint32_t width, uint32_t height,
                       uint32_t layerCount)
{
    auto& commandBuffer = *static_cast<CommandBufferImpl*>(object);
    // No compute encoder may follow a suspended pass, so barriers held for
    // one go first.
    if (desc.suspending && !desc.resuming && commandBuffer.pendingCompute.before)
    {
        passOnBarriers(commandBuffer);
    }
    endEncoders(commandBuffer);
    @autoreleasepool
    {
        MTL4RenderPassDescriptor* pass = [MTL4RenderPassDescriptor new];
        for (size_t i = 0; i < desc.colorAttachments.size(); ++i)
        {
            const ColorAttachment& color = desc.colorAttachments[i];
            if (!color.view)
            {
                continue; // a gap
            }
            MTLRenderPassColorAttachmentDescriptor* attachment = pass.colorAttachments[i];
            setTarget(attachment, *static_cast<const AttachmentViewCommon*>(color.view));
            attachment.loadAction = toLoadAction(color.loadOp);
            attachment.storeAction = toStoreAction(color.storeOp);
            const float* c = color.clearValue.color;
            attachment.clearColor = MTLClearColorMake(c[0], c[1], c[2], c[3]);
        }
        if (desc.depthStencilAttachment && desc.depthStencilAttachment->view)
        {
            const DepthStencilAttachment& depthStencil = *desc.depthStencilAttachment;
            const auto& view = *static_cast<const AttachmentViewCommon*>(depthStencil.view);
            // Read-only planes need nothing here: Metal has no read-only
            // attachments, and pipelines that match them don't write.
            MTLRenderPassDepthAttachmentDescriptor* depth = pass.depthAttachment;
            setTarget(depth, view);
            depth.loadAction = toLoadAction(depthStencil.depthLoadOp);
            depth.storeAction = toStoreAction(depthStencil.depthStoreOp);
            depth.clearDepth = depthStencil.clearValue.depth;
            if (hasTraits(view.format, FormatTraits::Stencil))
            {
                MTLRenderPassStencilAttachmentDescriptor* stencil = pass.stencilAttachment;
                setTarget(stencil, view);
                stencil.loadAction = toLoadAction(depthStencil.stencilLoadOp);
                stencil.storeAction = toStoreAction(depthStencil.stencilStoreOp);
                stencil.clearStencil = depthStencil.clearValue.stencil;
            }
        }
        pass.renderTargetWidth = width;
        pass.renderTargetHeight = height;
        pass.renderTargetArrayLength = layerCount > 1 ? layerCount : 0;
        // Every pass gets the device's occlusion counters (see
        // GraphicsDeviceImpl::visibilityBuffer). Accumulate: a split pass or
        // another pass on the same queue mustn't clear other queries.
        pass.visibilityResultBuffer = static_cast<GraphicsDeviceImpl*>(commandBuffer.device)->visibilityBuffer;
        pass.visibilityResultType = MTLVisibilityResultTypeAccumulate;
        MTL4RenderEncoderOptions options = MTL4RenderEncoderOptionNone;
        if (desc.suspending)
        {
            options |= MTL4RenderEncoderOptionSuspending;
        }
        if (desc.resuming)
        {
            options |= MTL4RenderEncoderOptionResuming;
        }
        id<MTL4RenderCommandEncoder> encoder = [commandBuffer.commandBuffer renderCommandEncoderWithDescriptor:pass
                                                                                                       options:options];
        startEncoder(commandBuffer, encoder, width, height);
    }
}

void cmdEndRendering(CommandBufferCommon* object)
{
    endEncoders(*static_cast<CommandBufferImpl*>(object));
}

void cmdBindVertexBuffers(CommandBufferCommon* object, uint32_t firstSlot,
                          std::span<const VertexBufferBinding> bindings)
{
    // Vertex buffers live in the argument table, after the shader contract's
    // three buffers; pipelines declare dynamic strides (MetalPipeline.mm).
    auto& commandBuffer = *static_cast<CommandBufferImpl*>(object);
    for (size_t i = 0; i < bindings.size(); ++i)
    {
        const VertexBufferBinding& binding = bindings[i];
        uint64_t address = binding.buffer ? static_cast<BufferCommon*>(binding.buffer)->gpuAddress + binding.offset : 0;
        [commandBuffer.arguments setAddress:address
                            attributeStride:binding.stride
                                    atIndex:vertexBufferBase + firstSlot + i];
    }
}

void cmdBindIndexBuffer(CommandBufferCommon* object, BufferCommon* buffer, uint64_t offset, uint64_t size,
                        IndexFormat format)
{
    auto& commandBuffer = *static_cast<CommandBufferImpl*>(object);
    commandBuffer.indexAddress = buffer->gpuAddress + offset;
    commandBuffer.indexLength = size;
    commandBuffer.indexType = format == IndexFormat::Uint16 ? MTLIndexTypeUInt16 : MTLIndexTypeUInt32;
}

void cmdSetViewports(CommandBufferCommon* object, std::span<const Viewport> viewports)
{
    MTLViewport native[limits::maxViewports];
    size_t count = viewports.size() < limits::maxViewports ? viewports.size() : limits::maxViewports;
    for (size_t i = 0; i < count; ++i)
    {
        const Viewport& v = viewports[i];
        native[i] = {v.x, v.y, v.width, v.height, v.minDepth, v.maxDepth};
    }
    [static_cast<CommandBufferImpl*>(object)->renderEncoder setViewports:native count:count];
}

void cmdSetScissors(CommandBufferCommon* object, std::span<const Rect> scissors)
{
    // Slag validates non-negative origins.
    MTLScissorRect native[limits::maxViewports];
    size_t count = scissors.size() < limits::maxViewports ? scissors.size() : limits::maxViewports;
    for (size_t i = 0; i < count; ++i)
    {
        const Rect& r = scissors[i];
        native[i] = {NSUInteger(r.x), NSUInteger(r.y), r.width, r.height};
    }
    [static_cast<CommandBufferImpl*>(object)->renderEncoder setScissorRects:native count:count];
}

void cmdSetBlendConstant(CommandBufferCommon* object, const float constant[4])
{
    auto& commandBuffer = *static_cast<CommandBufferImpl*>(object);
    for (int i = 0; i < 4; ++i)
    {
        commandBuffer.blendConstant[i] = constant[i];
    }
    commandBuffer.blendConstantSet = true;
    if (commandBuffer.renderEncoder)
    {
        [commandBuffer.renderEncoder setBlendColorRed:constant[0] green:constant[1] blue:constant[2] alpha:constant[3]];
    }
}

void cmdSetStencilReference(CommandBufferCommon* object, uint8_t reference)
{
    auto& commandBuffer = *static_cast<CommandBufferImpl*>(object);
    commandBuffer.stencilReference = reference;
    if (commandBuffer.renderEncoder)
    {
        [commandBuffer.renderEncoder setStencilReferenceValue:reference];
    }
}

// Kept, like D3D12's, across render passes; set on the encoder by the next
// draw whose pipeline has the test.
void cmdSetDepthBounds(CommandBufferCommon* object, float minDepth, float maxDepth)
{
    auto& commandBuffer = *static_cast<CommandBufferImpl*>(object);
    commandBuffer.depthBounds[0] = minDepth;
    commandBuffer.depthBounds[1] = maxDepth;
}

void cmdDraw(CommandBufferCommon* object, uint32_t vertexCount, uint32_t instanceCount, uint32_t firstVertex,
             uint32_t firstInstance)
{
    auto& commandBuffer = *static_cast<CommandBufferImpl*>(object);
    [prepareDraw(commandBuffer) drawPrimitives:commandBuffer.pipeline->primitiveType
                                   vertexStart:firstVertex
                                   vertexCount:vertexCount
                                 instanceCount:instanceCount
                                  baseInstance:firstInstance];
}

void cmdDrawIndexed(CommandBufferCommon* object, uint32_t indexCount, uint32_t instanceCount, uint32_t firstIndex,
                    int32_t vertexOffset, uint32_t firstInstance)
{
    // Metal 4 takes no first index: the index buffer starts there.
    auto& commandBuffer = *static_cast<CommandBufferImpl*>(object);
    uint64_t skipped = uint64_t(firstIndex) * indexSize(commandBuffer.indexType);
    uint64_t length = commandBuffer.indexLength > skipped ? commandBuffer.indexLength - skipped : 0;
    [prepareDraw(commandBuffer) drawIndexedPrimitives:commandBuffer.pipeline->primitiveType
                                           indexCount:indexCount
                                            indexType:commandBuffer.indexType
                                          indexBuffer:commandBuffer.indexAddress + skipped
                                    indexBufferLength:length
                                        instanceCount:instanceCount
                                           baseVertex:vertexOffset
                                         baseInstance:firstInstance];
}

void cmdIndirectDraw(CommandBufferImpl& commandBuffer, IndirectKind kind, uint64_t argumentAddress)
{
    // Slag's argument layouts are Metal's MTLDrawPrimitivesIndirectArguments
    // and MTLDrawIndexedPrimitivesIndirectArguments (ADR 0047).
    id<MTL4RenderCommandEncoder> encoder = prepareDraw(commandBuffer);
    if (kind == IndirectKind::Draw)
    {
        [encoder drawPrimitives:commandBuffer.pipeline->primitiveType indirectBuffer:argumentAddress];
        return;
    }
    [encoder drawIndexedPrimitives:commandBuffer.pipeline->primitiveType
                         indexType:commandBuffer.indexType
                       indexBuffer:commandBuffer.indexAddress
                 indexBufferLength:commandBuffer.indexLength
                    indirectBuffer:argumentAddress];
}

// A render pass with no draws: the MSAA layer is loaded and resolved by the
// store action, Metal's resolve path (ADR 0074).
void cmdResolveTexture(CommandBufferCommon* object, TextureCommon* destination, uint32_t destinationMip,
                       uint32_t destinationLayer, TextureCommon* source, uint32_t sourceLayer)
{
    auto& commandBuffer = *static_cast<CommandBufferImpl*>(object);
    endEncoders(commandBuffer);
    @autoreleasepool
    {
        MTL4RenderPassDescriptor* pass = [MTL4RenderPassDescriptor new];
        MTLRenderPassColorAttachmentDescriptor* attachment = pass.colorAttachments[0];
        attachment.texture = static_cast<TextureImpl*>(source)->texture;
        attachment.slice = sourceLayer;
        attachment.loadAction = MTLLoadActionLoad;
        attachment.storeAction = MTLStoreActionMultisampleResolve;
        attachment.resolveTexture = static_cast<TextureImpl*>(destination)->texture;
        attachment.resolveLevel = destinationMip;
        attachment.resolveSlice = destinationLayer;
        pass.renderTargetWidth = source->width;
        pass.renderTargetHeight = source->height;
        id<MTL4RenderCommandEncoder> encoder =
            [commandBuffer.commandBuffer renderCommandEncoderWithDescriptor:pass options:MTL4RenderEncoderOptionNone];
        applyPendingRender(commandBuffer, encoder);
        [encoder endEncoding];
    }
}

} // namespace slag::metal
