// Heap writes (ADRs 0031, 0073, 0074). Each heap entry is 8 bytes that
// slag.slang reads: a buffer's GPU address, or a texture's or sampler's
// gpuResourceID.

#include "common/Logging.h"
#include "metal/MetalBackend.h"

namespace slag::metal {

void writeBufferDescriptor(GraphicsDeviceCommon* common, uint32_t index, const BufferDescriptorInfo& info)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    auto* entries = static_cast<uint64_t*>(device.resourceHeap.contents);
    switch (info.kind)
    {
    case BufferDescriptorKind::Constant:
    case BufferDescriptorKind::Raw:
    case BufferDescriptorKind::Structured:
    case BufferDescriptorKind::RWRaw:
    case BufferDescriptorKind::RWStructured:
        // A bare address: the shader's type gives the layout; the size isn't
        // kept, so there are no bounds (ADR 0073).
        entries[index] = info.address;
        return;
    case BufferDescriptorKind::Typed:
    case BufferDescriptorKind::RWTyped:
        // Needs a texture buffer view (a format), which comes with textures.
        entries[index] = 0;
        logMessage(messageSink(device.instance), MessageSeverity::Error, MessageSource::Slag,
                   "slag: typed buffer descriptors aren't implemented on Metal yet (slot %u)", index);
        return;
    }
}

} // namespace slag::metal
