#pragma once

// Instance, InstanceDesc, backend-options union, debug message callback (ADRs 0008, 0010, 0011, 0065, 0066, 0067).

#include <slag/Flags.h>
#include <slag/Result.h>

#include <cstddef>
#include <cstdint>
#include <span>

namespace slag {

class GraphicsDevice;

// Values from 0x80 up are reserved for external backends (ADR 0065).
enum class Backend : uint8_t
{
    D3D12 = 0,
    Vulkan = 1,
    Metal = 2, // Metal 4 on macOS (ADR 0074)
};

// Backend validation layers (ADR 0010). Slag's own checks are controlled by
// SLAG_VALIDATION at compile time (ADR 0067).
enum class ValidationFlags : uint32_t
{
    None = 0,
    Api = 1u << 0,
    GpuAssisted = 1u << 1,
    Synchronization = 1u << 2,
};
SLAG_FLAGS(ValidationFlags)

enum class ValidationFailureAction : uint8_t
{
    Break,
    Continue,
    Abort,
};

enum class MessageSeverity : uint8_t
{
    Error,
    Warning,
    Info,
};

enum class MessageSource : uint8_t
{
    Slag,
    Backend,
};

enum class DevicePreference : uint8_t
{
    HighPerformance,
    LowPower,
};

// One message for the debug callback. A struct so fields can be added
// without changing the callback's type.
struct DebugMessage
{
    MessageSeverity severity = MessageSeverity::Error;
    MessageSource source = MessageSource::Slag;
    const char* text = nullptr; // valid only during the call
};

// May be called from any thread, concurrently.
using DebugMessageFn = void (*)(const DebugMessage& message, void* userData);

// Slag's own CPU allocations (ADR 0066). Must be thread-safe. Null callbacks
// mean aligned malloc/free.
struct AllocatorCallbacks
{
    void* (*allocate)(size_t size, size_t alignment, void* userData) = nullptr;
    void (*free)(void* pointer, size_t size, void* userData) = nullptr;
    void* userData = nullptr;
};

// Backend-specific instance options (ADR 0010). Empty in v1.
struct D3D12Options
{};

struct VulkanOptions
{};

struct MetalOptions
{};

union BackendOptions
{
    D3D12Options d3d12 = {};
    VulkanOptions vulkan;
    MetalOptions metal;
#ifdef SLAG_EXTERNAL_BACKEND_OPTIONS
#include SLAG_EXTERNAL_BACKEND_OPTIONS
#endif
};

struct InstanceDesc
{
#if defined(_WIN32)
    Backend backend = Backend::D3D12;
#elif defined(__APPLE__)
    Backend backend = Backend::Metal;
#else
    Backend backend = Backend::Vulkan;
#endif
    ValidationFlags validationFlags = ValidationFlags::None;
    ValidationFailureAction validationFailureAction = ValidationFailureAction::Break;
    DebugMessageFn messageCallback = nullptr;
    void* messageUserData = nullptr;
    AllocatorCallbacks allocatorCallbacks;
    DevicePreference devicePreference = DevicePreference::HighPerformance;
    bool allowSoftwareDevices = false;
    bool crashDiagnostics = false;
    const char* applicationName = nullptr;
    uint32_t applicationVersion = 0;
    const char* engineName = nullptr;
    uint32_t engineVersion = 0;
    BackendOptions backendOptions;
    const char* debugName = nullptr;
    uint64_t userData = 0;
};

class Instance
{
public:
    // Devices meeting the baseline, in preference order (ADRs 0008, 0012).
    std::span<GraphicsDevice* const> graphicsDevices() const;

    uint64_t userData() const;
    void setUserData(uint64_t value);

    Instance(const Instance&) = delete;
    Instance& operator=(const Instance&) = delete;

protected:
    Instance() = default;
    ~Instance() = default;
};

Result<Instance*> createInstance(const InstanceDesc& desc);
void destroy(Instance* instance);
bool isBackendAvailable(Backend backend);

} // namespace slag
