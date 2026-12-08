#include "common/Formats.h"
#include "common/Logging.h"
#include "metal/MetalBackend.h"

#include <cstring>

namespace slag::metal {

namespace {

// PCI vendor ID reported for Apple GPUs.
constexpr uint32_t appleVendorId = 0x106B;

void copyString(char* destination, size_t size, NSString* source)
{
    const char* text = source ? source.UTF8String : "";
    std::strncpy(destination, text ? text : "", size - 1);
    destination[size - 1] = '\0';
}

// Why a device can't run Slag, or null (ADR 0074: Metal 4, Apple silicon).
const char* baselineFailure(id<MTLDevice> device)
{
    if (![device supportsFamily:MTLGPUFamilyApple7])
    {
        return "not an Apple GPU of family 7 or later (Apple silicon)";
    }
    if (@available(macOS 26.0, *))
    {
        if (![device supportsFamily:MTLGPUFamilyMetal4])
        {
            return "no Metal 4 support";
        }
        return nullptr;
    }
    return "macOS 26 or later is needed for Metal 4";
}

void fillInfo(id<MTLDevice> device, GraphicsDeviceInfo& info)
{
    copyString(info.name, sizeof(info.name), device.name);
    // Metal has no driver version: the OS version stands in, for logging.
    copyString(info.driverVersion, sizeof(info.driverVersion), NSProcessInfo.processInfo.operatingSystemVersionString);
    info.vendorId = appleVendorId;
    info.deviceId = 0; // no PCI device ID on Apple silicon
    info.deviceType = GraphicsDeviceType::Integrated;
    // Unified memory: everything the GPU uses is shared system memory.
    info.dedicatedMemoryBytes = 0;
    info.sharedMemoryBytes = device.recommendedMaxWorkingSetSize;
}

void fillCapabilities(id<MTLDevice> device, GraphicsDeviceCapabilities& capabilities)
{
    // Only what is known now; the rest stays off until the backend
    // implements it (ADR 0015: never silently emulated).
    capabilities.unifiedMemory = device.hasUnifiedMemory;
    capabilities.maxBufferSize = device.maxBufferLength;
    // All memory is GPU memory the CPU can write (as Vulkan decides for
    // integrated GPUs).
    capabilities.gpuUploadMemory = device.hasUnifiedMemory;
    // MTLSamplerDescriptor reductionMode and lodBias: Apple10 GPUs only.
    bool apple10 = [device supportsFamily:MTLGPUFamilyApple10];
    capabilities.samplerReduction = apple10;
    capabilities.samplerLodBias = apple10;
    capabilities.depthBounds = apple10; // setDepthTestMinBound:maxBound:
    // Every Metal queue runs any work, so copy queues write timestamps too;
    // sampleTimestamps calibrates the device's one GPU clock (ADR 0051).
    capabilities.copyQueueTimestamps = true;
    capabilities.timestampCalibration = true;
    // Presented handlers count shown frames (ADR 0057).
    capabilities.frameLatency = true;
}

void destroyImpl(InstanceImpl* instance)
{
    for (GraphicsDevice* device : instance->devices)
    {
        instance->allocator.destroy(static_cast<GraphicsDeviceImpl*>(device));
    }
    instance->devices.clear();
    HostAllocator allocator = instance->allocator;
    allocator.destroy(instance);
}

Status listDevices(InstanceImpl& instance)
{
    @autoreleasepool
    {
        // Apple silicon Macs have one GPU, so the device preference has
        // nothing to order.
        NSArray<id<MTLDevice>>* devices = MTLCopyAllDevices();
        for (id<MTLDevice> mtlDevice in devices)
        {
            const char* failure = baselineFailure(mtlDevice);
            if (failure)
            {
                logMessage(messageSink(&instance), MessageSeverity::Info, MessageSource::Slag,
                           "slag: device \"%s\" skipped: %s", mtlDevice.name.UTF8String, failure);
                continue;
            }
            FormatSupport formatSupport[pixelFormatCount];
            queryFormatSupport(mtlDevice, formatSupport);
            if (!meetsFormatBaseline(instance, mtlDevice.name.UTF8String, formatSupport))
            {
                continue;
            }
            auto* device = instance.allocator.create<GraphicsDeviceImpl>();
            if (!device)
            {
                return Status::OutOfHostMemory;
            }
            device->instance = &instance;
            device->functions = instance.functions;
            device->device = mtlDevice;
            for (Vector<CommandQueue*>& queues : device->queues)
            {
                queues = Vector<CommandQueue*>(&instance.allocator);
            }
            fillInfo(mtlDevice, device->info);
            fillCapabilities(mtlDevice, device->capabilities);
            for (size_t format = 0; format < pixelFormatCount; ++format)
            {
                device->formatSupport[format] = formatSupport[format];
            }
            if (!instance.devices.pushBack(device))
            {
                instance.allocator.destroy(device);
                return Status::OutOfHostMemory;
            }
        }
    }
    return Status::Ok;
}

} // namespace

Result<InstanceCommon*> createInstance(const InstanceDesc& desc, const HostAllocator& allocator)
{
    auto* instance = allocator.create<InstanceImpl>();
    if (!instance)
    {
        return Status::OutOfHostMemory;
    }
    initInstanceCommon(*instance, desc, *slagBackend_metal(), allocator);
    Status status = listDevices(*instance);
    if (status != Status::Ok)
    {
        destroyImpl(instance);
        return status;
    }
    return static_cast<InstanceCommon*>(instance);
}

void destroyInstance(InstanceCommon* instance)
{
    destroyImpl(static_cast<InstanceImpl*>(instance));
}

} // namespace slag::metal
