// Entry points that do nothing on Metal (ADR 0074): slot poisoning is
// D3D12's (ADR 0031), and Metal reports nothing more about a lost device
// than the error in the message reportDeviceLost already sent.

#include "metal/MetalBackend.h"

#pragma clang diagnostic ignored "-Wunused-parameter"

namespace slag::metal {

void poisonResourceSlot(GraphicsDeviceCommon* device, uint32_t index, const SlotDescription& description) {}

bool describeDeviceLoss(GraphicsDeviceCommon* device, char* text, size_t size)
{
    return false;
}

} // namespace slag::metal
