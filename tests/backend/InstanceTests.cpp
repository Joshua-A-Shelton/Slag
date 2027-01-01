#include <slag/GraphicsDevice.h>
#include <slag/Instance.h>
#include <slag/PixelFormat.h>

#include <doctest/doctest.h>

#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

namespace {

struct Messages
{
    std::vector<std::string> errors;
    std::vector<std::string> other;
};

void collect(const slag::DebugMessage& debugMessage, void* userData)
{
    slag::MessageSeverity severity = debugMessage.severity;
    const char* message = debugMessage.text;
    auto* messages = static_cast<Messages*>(userData);
    (severity == slag::MessageSeverity::Error ? messages->errors : messages->other).push_back(message);
}

const char* typeName(slag::GraphicsDeviceType type)
{
    switch (type)
    {
    case slag::GraphicsDeviceType::Discrete:
        return "discrete";
    case slag::GraphicsDeviceType::Integrated:
        return "integrated";
    case slag::GraphicsDeviceType::Software:
        return "software";
    }
    return "?";
}

} // namespace

#ifdef SLAG_BACKEND_VULKAN
TEST_CASE("Vulkan: createInstance lists devices meeting the baseline")
{
    Messages messages;
    slag::InstanceDesc desc;
    desc.backend = slag::Backend::Vulkan;
    desc.validationFlags = slag::ValidationFlags::Api;
    desc.messageCallback = collect;
    desc.messageUserData = &messages;
    desc.applicationName = "slag_backend_tests";

    slag::Result<slag::Instance*> result = slag::createInstance(desc);
    REQUIRE(static_cast<bool>(result));
    slag::Instance* instance = result.value();

    std::span<slag::GraphicsDevice* const> devices = instance->graphicsDevices();
    CHECK_FALSE(devices.empty());
    for (slag::GraphicsDevice* device : devices)
    {
        const slag::GraphicsDeviceInfo& info = device->info();
        MESSAGE(info.name << " (" << std::string(typeName(info.deviceType)) << ", " << info.driverVersion << ", "
                          << info.dedicatedMemoryBytes / (1024 * 1024) << " MiB dedicated)");
        CHECK(std::strlen(info.name) > 0);
        CHECK(info.vendorId != 0);
    }

    // Preference order: no device ranks better than the one before it.
    for (size_t i = 1; i < devices.size(); ++i)
    {
        bool previousDiscrete = devices[i - 1]->info().deviceType == slag::GraphicsDeviceType::Discrete;
        bool currentDiscrete = devices[i]->info().deviceType == slag::GraphicsDeviceType::Discrete;
        CHECK((previousDiscrete || !currentDiscrete));
    }

    devices[0]->setUserData(42);
    CHECK(devices[0]->userData() == 42);

    slag::destroy(instance);
    for (const std::string& error : messages.errors)
    {
        MESSAGE("error: " << error);
    }
    CHECK(messages.errors.empty());
}
#endif

#ifdef SLAG_BACKEND_METAL
TEST_CASE("Metal: createInstance lists devices meeting the baseline")
{
    Messages messages;
    slag::InstanceDesc desc;
    desc.backend = slag::Backend::Metal;
    desc.validationFlags = slag::ValidationFlags::Api;
    desc.messageCallback = collect;
    desc.messageUserData = &messages;
    desc.applicationName = "slag_backend_tests";

    slag::Result<slag::Instance*> result = slag::createInstance(desc);
    REQUIRE(static_cast<bool>(result));
    slag::Instance* instance = result.value();

    std::span<slag::GraphicsDevice* const> devices = instance->graphicsDevices();
    CHECK_FALSE(devices.empty());
    for (slag::GraphicsDevice* device : devices)
    {
        const slag::GraphicsDeviceInfo& info = device->info();
        MESSAGE(info.name << " (" << std::string(typeName(info.deviceType)) << ", " << info.driverVersion << ", "
                          << info.dedicatedMemoryBytes / (1024 * 1024) << " MiB dedicated)");
        CHECK(std::strlen(info.name) > 0);
        CHECK(info.vendorId != 0);
    }

    // Preference order: no device ranks better than the one before it.
    for (size_t i = 1; i < devices.size(); ++i)
    {
        bool previousDiscrete = devices[i - 1]->info().deviceType == slag::GraphicsDeviceType::Discrete;
        bool currentDiscrete = devices[i]->info().deviceType == slag::GraphicsDeviceType::Discrete;
        CHECK((previousDiscrete || !currentDiscrete));
    }

    devices[0]->setUserData(42);
    CHECK(devices[0]->userData() == 42);

    slag::destroy(instance);
    for (const std::string& error : messages.errors)
    {
        MESSAGE("error: " << error);
    }
    CHECK(messages.errors.empty());
}
#endif

namespace {

// Every listed device supports the guaranteed table (docs/format-support.md);
// the ◐ entries are what this checks on real drivers (open item 16).
void checkFormatSupport(slag::Backend backend)
{
    Messages messages;
    slag::InstanceDesc desc;
    desc.backend = backend;
    desc.allowSoftwareDevices = true;
    desc.messageCallback = collect;
    desc.messageUserData = &messages;
    slag::Result<slag::Instance*> result = slag::createInstance(desc);
    // Why a GPU wasn't used, for machines only the logs come back from.
    for (const std::string& message : messages.other)
    {
        if (message.starts_with("slag:"))
        {
            MESSAGE(message);
        }
    }
    REQUIRE(static_cast<bool>(result));
    for (slag::GraphicsDevice* device : result.value()->graphicsDevices())
    {
        MESSAGE(device->info().name << " (" << std::string(typeName(device->info().deviceType)) << ", "
                                    << device->info().driverVersion << ")");
        CAPTURE(std::string(device->info().name));
        CHECK(device->formatSupport(slag::PixelFormat::Undefined) == slag::FormatSupport::None);
        CHECK((device->formatSupport(slag::PixelFormat::R8G8B8A8Unorm) & slag::FormatSupport::RenderTarget) !=
              slag::FormatSupport::None);
        CHECK((device->formatSupport(slag::PixelFormat::BC7Unorm) & slag::FormatSupport::RenderTarget) ==
              slag::FormatSupport::None); // never reported, even if offered
        CHECK(device->formatSupport(slag::PixelFormat::R32G32B32Float) == slag::FormatSupport::VertexBuffer);
    }
    slag::destroy(result.value());
}

} // namespace

#ifdef SLAG_BACKEND_VULKAN
TEST_CASE("Vulkan: format support covers the guaranteed table")
{
    checkFormatSupport(slag::Backend::Vulkan);
}
#endif

#ifdef SLAG_BACKEND_D3D12
TEST_CASE("D3D12: format support covers the guaranteed table")
{
    checkFormatSupport(slag::Backend::D3D12);
}
#endif

#ifdef SLAG_BACKEND_METAL
TEST_CASE("Metal: format support covers the guaranteed table")
{
    checkFormatSupport(slag::Backend::Metal);
}
#endif
