// Entry points the Metal backend doesn't implement yet (ADR 0074): each
// fails with Unsupported, or does nothing when it can't fail. They move into
// their own Metal*.mm files as the backend grows.

#include "metal/MetalBackend.h"

#pragma clang diagnostic ignored "-Wunused-parameter"

namespace slag::metal {

void swapBufferNative(BufferCommon* a, BufferCommon* b) {}

void swapTextureNative(TextureCommon* a, TextureCommon* b) {}

void swapAttachmentViewNative(AttachmentViewCommon* a, AttachmentViewCommon* b) {}

void cmdRecordMoves(CommandBufferCommon* commandBuffer, const MoveEntry* moves, size_t count) {}

void poisonResourceSlot(GraphicsDeviceCommon* device, uint32_t index, const SlotDescription& description) {}

bool describeDeviceLoss(GraphicsDeviceCommon* device, char* text, size_t size)
{
    return false;
}

} // namespace slag::metal
