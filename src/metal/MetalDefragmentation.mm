// Defragmentation (ADRs 0062, 0074): native object swaps and a pass's copies.

#include "metal/MetalBackend.h"

#include <utility>

namespace slag::metal {

void swapBufferNative(BufferCommon* a, BufferCommon* b)
{
    auto* first = static_cast<BufferImpl*>(a);
    auto* second = static_cast<BufferImpl*>(b);
    std::swap(first->buffer, second->buffer);
    std::swap(first->mapped, second->mapped);
    std::swap(first->gpuAddress, second->gpuAddress);
}

void swapTextureNative(TextureCommon* a, TextureCommon* b)
{
    std::swap(static_cast<TextureImpl*>(a)->texture, static_cast<TextureImpl*>(b)->texture);
}

void swapAttachmentViewNative(AttachmentViewCommon* a, AttachmentViewCommon* b)
{
    std::swap(static_cast<AttachmentViewImpl*>(a)->target, static_cast<AttachmentViewImpl*>(b)->target);
}

// Metal has no layouts, so only the copies are recorded: every earlier use
// of a moved resource is in an earlier submit, which this one starts after
// (ADR 0049), and nothing uses the new resources until a later submit.
// Whole-resource blits copy every mip, layer and plane. Textures passed as
// Undefined aren't copied (ADR 0062).
void cmdRecordMoves(CommandBufferCommon* object, const MoveEntry* moves, size_t count)
{
    auto& commandBuffer = *static_cast<CommandBufferImpl*>(object);
    for (size_t i = 0; i < count; ++i)
    {
        const MoveEntry& move = moves[i];
        if (move.buffer)
        {
            [computeEncoder(commandBuffer) copyFromBuffer:static_cast<BufferImpl*>(move.buffer)->buffer
                                             sourceOffset:0
                                                 toBuffer:static_cast<BufferImpl*>(move.newBuffer)->buffer
                                        destinationOffset:0
                                                     size:move.buffer->size];
        }
        else if (move.texture && move.layout != TextureLayout::Undefined)
        {
            [computeEncoder(commandBuffer) copyFromTexture:static_cast<TextureImpl*>(move.texture)->texture
                                                 toTexture:static_cast<TextureImpl*>(move.newTexture)->texture];
        }
    }
}

} // namespace slag::metal
