// What a lost device leaves behind (ADR 0054), without a real GPU fault:
// D3D12 can remove its device on request, and the other backends are told
// that theirs is lost. Uses internals, and builds as Objective-C++ with the
// Metal backend.

#include "TestDevice.h"

#include "common/Objects.h"
#ifdef SLAG_BACKEND_D3D12
#include "d3d12/D3D12Backend.h"
#endif
#ifdef SLAG_BACKEND_METAL
#include "metal/MetalBackend.h"
#endif
#ifdef SLAG_BACKEND_VULKAN
#include "vulkan/VkBackend.h"
#endif

#include <slag/CommandQueue.h>
#include <slag/Semaphore.h>
#include <slag/Swapchain.h>

#include <chrono>
#include <cstdint>
#include <string>
#include <thread>

namespace {

[[maybe_unused]] bool reported(const TestInstance& test, const char* text)
{
    for (const std::string& error : test.messages.errors)
    {
        if (error.find("was lost") != std::string::npos)
        {
            MESSAGE(error);
            return error.find(text) != std::string::npos;
        }
    }
    return false;
}

// After a loss: waits and signals say so, and every value counts as reached.
[[maybe_unused]] void checkLost(slag::GraphicsDevice* device, slag::Semaphore* semaphore)
{
    CHECK(device->status() == slag::Status::DeviceLost);
    CHECK(device->waitIdle().status() == slag::Status::DeviceLost);
    CHECK(device->commandQueue(slag::CommandQueueType::Graphics, 0)->waitIdle().status() == slag::Status::DeviceLost);
    CHECK(semaphore->wait(100, UINT64_MAX).status() == slag::Status::DeviceLost);
    CHECK(semaphore->signal(200).status() == slag::Status::DeviceLost);
    CHECK(semaphore->value() == UINT64_MAX);
}

// Loses the device from another thread while this one waits without a limit,
// so a wait that isn't woken fails by the test's own timeout.
template <class Lose, class Wait>
[[maybe_unused]] slag::Status loseDuring(Lose lose, Wait wait)
{
    std::thread other([&] {
        std::this_thread::sleep_for(std::chrono::milliseconds(100));
        lose();
    });
    slag::Status status = wait();
    other.join();
    return status;
}

} // namespace

#ifdef SLAG_BACKEND_VULKAN
TEST_CASE("Vulkan: a lost device's message says where to find the cause")
{
    TestInstance test(slag::Backend::Vulkan);
    slag::GraphicsDevice* device = test.firstDevice();
    REQUIRE(device);
    REQUIRE(static_cast<bool>(device->initialize({})));
    slag::Semaphore* semaphore = device->createSemaphore({}).value();
    REQUIRE(semaphore);
    auto* impl = static_cast<slag::vk::GraphicsDeviceImpl*>(static_cast<slag::GraphicsDeviceCommon*>(device));
    (void)slag::vk::deviceLost(*impl);
    CHECK(reported(test, impl->deviceFault ? "; turn on InstanceDesc::crashDiagnostics for the cause" : "was lost"));
    checkLost(device, semaphore);
    device->destroy(semaphore);
    device->shutdown();
    // The device itself is fine, so it starts again.
    CHECK(static_cast<bool>(device->initialize({})));
    CHECK(device->status() == slag::Status::Ok);
    device->shutdown();
}
#endif

#ifdef SLAG_BACKEND_D3D12
TEST_CASE("D3D12: a removed device wakes waits and says why")
{
    TestInstance test(slag::Backend::D3D12);
    slag::GraphicsDevice* device = test.firstDevice();
    REQUIRE(device);
    REQUIRE(static_cast<bool>(device->initialize({})));
    auto* impl = static_cast<slag::d3d12::GraphicsDeviceImpl*>(static_cast<slag::GraphicsDeviceCommon*>(device));
    slag::Semaphore* semaphore = device->createSemaphore({}).value();
    REQUIRE(semaphore);
    CHECK(WaitForSingleObject(impl->lostEvent, 0) == WAIT_TIMEOUT);
    slag::Status status =
        loseDuring([&] { impl->device->RemoveDevice(); }, [&] { return semaphore->wait(1, UINT64_MAX).status(); });
    CHECK(status == slag::Status::DeviceLost);
    // What waitForNextFrame watches.
    CHECK(WaitForSingleObject(impl->lostEvent, 1000) == WAIT_OBJECT_0);
    CHECK(reported(test, ": the GPU was removed or its driver was updated (DXGI_ERROR_DEVICE_REMOVED)"));
    checkLost(device, semaphore);
    device->destroy(semaphore);
    device->shutdown();
}

TEST_CASE("D3D12: waitForNextFrame ends when the device is removed")
{
    TestInstance test(slag::Backend::D3D12);
    slag::GraphicsDevice* device = test.firstDevice();
    REQUIRE(device);
    REQUIRE(static_cast<bool>(device->initialize({})));
    auto* impl = static_cast<slag::d3d12::GraphicsDeviceImpl*>(static_cast<slag::GraphicsDeviceCommon*>(device));
    HWND window = CreateWindowExW(0, L"STATIC", L"slag device loss", WS_OVERLAPPEDWINDOW, 0, 0, 64, 64, nullptr,
                                  nullptr, GetModuleHandleW(nullptr), nullptr);
    slag::Swapchain* swapchain = nullptr;
    if (window)
    {
        swapchain = device
                        ->createSwapchain(
                            {.window = {.kind = slag::WindowKind::Win32, .window = reinterpret_cast<uint64_t>(window)},
                             .queue = device->commandQueue(slag::CommandQueueType::Graphics, 0),
                             .width = 64,
                             .height = 64})
                        .value();
    }
    if (swapchain)
    {
        // Nothing is presented, so the second wait has nothing to wake it.
        CHECK(swapchain->waitForNextFrame(UINT64_MAX).status() == slag::Status::Ok);
        CHECK(swapchain->waitForNextFrame(20'000'000).status() == slag::Status::Timeout);
        slag::Status status = loseDuring([&] { impl->device->RemoveDevice(); },
                                         [&] { return swapchain->waitForNextFrame(UINT64_MAX).status(); });
        CHECK(status == slag::Status::DeviceLost);
        device->destroy(swapchain);
    }
    else
    {
        MESSAGE("skipped: no window can be presented to here (no desktop)");
    }
    if (window)
    {
        DestroyWindow(window);
    }
    device->shutdown();
}
#endif

#ifdef SLAG_BACKEND_METAL
@interface SlagTestFeedback : NSObject <MTL4CommitFeedback>
@property(nonatomic, nullable) NSError* error;
@property(nonatomic) CFTimeInterval GPUStartTime;
@property(nonatomic) CFTimeInterval GPUEndTime;
@end
@implementation SlagTestFeedback
@end

TEST_CASE("Metal: a lost device wakes every kind of wait and says why")
{
    NSError* error = [NSError errorWithDomain:MTL4CommandQueueErrorDomain
                                         code:MTL4CommandQueueErrorTimeout
                                     userInfo:@{NSLocalizedDescriptionKey : @"the test's own error"}];
    TestInstance test(slag::Backend::Metal);
    slag::GraphicsDevice* device = test.firstDevice();
    if (!device)
    {
        MESSAGE("skipped: no Metal 4 device");
        return;
    }
    auto* impl = static_cast<slag::metal::GraphicsDeviceImpl*>(static_cast<slag::GraphicsDeviceCommon*>(device));
    auto lose = [&] {
        slag::metal::loseDevice(*impl, error);
    };
    slag::Status status = slag::Status::Ok;
    slag::Semaphore* semaphore = nullptr;
    auto start = [&] {
        test.messages.errors.clear();
        REQUIRE(static_cast<bool>(device->initialize({})));
        semaphore = device->createSemaphore({}).value();
        REQUIRE(semaphore);
    };
    auto finish = [&] {
        CHECK(status == slag::Status::DeviceLost);
        CHECK(reported(test, ": the test's own error (MTL4CommandQueueErrorDomain 1)"));
        checkLost(device, semaphore);
        CHECK(impl->blockedWaits == nullptr);
        device->destroy(semaphore);
        device->shutdown();
    };

    SUBCASE("semaphores")
    {
        start();
        slag::Semaphore* second = device->createSemaphore({}).value();
        slag::SemaphoreValue values[] = {{semaphore, 1}, {second, 1}};
        // A wait that ends by itself leaves nothing behind.
        CHECK(slag::waitSemaphores(values, slag::WaitMode::All, 1'000'000).status() == slag::Status::Timeout);
        CHECK(impl->blockedWaits == nullptr);
        slag::Status any = slag::Status::Ok;
        std::thread another([&] { any = slag::waitSemaphores(values, slag::WaitMode::Any, UINT64_MAX).status(); });
        status =
            loseDuring(lose, [&] { return slag::waitSemaphores(values, slag::WaitMode::All, UINT64_MAX).status(); });
        another.join();
        CHECK(any == slag::Status::DeviceLost);
        device->destroy(second);
        finish();
    }
    SUBCASE("waitIdle")
    {
        start();
        // The queue waits for a value nobody signals, so it never goes idle.
        auto* queue = device->commandQueue(slag::CommandQueueType::Graphics, 0);
        slag::SemaphoreValue never = {semaphore, 1};
        REQUIRE(static_cast<bool>(queue->submit({.waits = {&never, 1}})));
        status = loseDuring(lose, [&] { return queue->waitIdle().status(); });
        // Let the queue finish, so nothing is left running.
        static_cast<slag::metal::SemaphoreImpl*>(static_cast<slag::SemaphoreCommon*>(semaphore))->event.signaledValue =
            1;
        finish();
    }
    SUBCASE("waitForNextFrame")
    {
        start();
        slag::metal::SwapchainImpl swapchain;
        swapchain.device = impl;
        swapchain.presented = dispatch_semaphore_create(0);
        swapchain.presentCount = 1; // a present whose handler never runs
        CHECK(slag::metal::waitForNextFrame(&swapchain, 1'000'000).status() == slag::Status::Timeout);
        status = loseDuring(lose, [&] { return slag::metal::waitForNextFrame(&swapchain, UINT64_MAX).status(); });
        finish();
    }
    SUBCASE("shutdown, with a commit whose handler never runs")
    {
        start();
        auto* queue = static_cast<slag::metal::CommandQueueImpl*>(
            static_cast<slag::CommandQueueCommon*>(device->commandQueue(slag::CommandQueueType::Graphics, 0)));
        dispatch_group_t pending = queue->pendingCommits;
        void (^handler)(id<MTL4CommitFeedback>) = queue->commitFeedback;
        dispatch_group_enter(pending);
        lose();
        status = device->status();
        finish();
        // The late handler finds no device to report to.
        test.messages.errors.clear();
        SlagTestFeedback* feedback = [SlagTestFeedback new];
        feedback.error = error;
        handler(feedback);
        test.checkNoErrors();
    }
}
#endif
