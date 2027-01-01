#include "TestDevice.h"

#include <slag/AttachmentView.h>
#include <slag/Buffer.h>
#include <slag/CommandBuffer.h>
#include <slag/GraphicsDevice.h>
#include <slag/Pipeline.h>
#include <slag/QueryPool.h>
#include <slag/Semaphore.h>
#include <slag/Texture.h>

#include <cstdint>
#include <cstring>
#include <fstream>
#include <iterator>
#include <string>
#include <vector>

namespace {

std::vector<char> readFile(const std::string& path)
{
    std::ifstream file(path, std::ios::binary);
    return {std::istreambuf_iterator<char>(file), std::istreambuf_iterator<char>()};
}

// Both formats of one shader entry point, kept alive for pipeline creation.
struct ShaderFiles
{
    std::vector<char> spirv;
    std::vector<char> dxil;
    std::vector<char> metal;
    std::vector<slag::ShaderBinary> binaries;

    ShaderFiles(const std::string& name, const std::string& entry)
    {
        spirv = readFile(std::string(SLAG_SHADER_DIR "/") + name + "." + entry + ".spv");
        dxil = readFile(std::string(SLAG_SHADER_DIR "/") + name + "." + entry + ".dxil");
        metal = readFile(std::string(SLAG_SHADER_DIR "/") + name + "." + entry + ".slagmetal");
        if (!dxil.empty())
        {
            binaries.push_back({slag::ShaderFormat::Dxil, dxil.data(), dxil.size()});
        }
        if (!spirv.empty())
        {
            binaries.push_back({slag::ShaderFormat::Spirv, spirv.data(), spirv.size()});
        }
        if (!metal.empty())
        {
            binaries.push_back({slag::ShaderFormat::Metallib, metal.data(), metal.size()});
        }
    }
};

struct Vertex
{
    float x, y;
    float r, g, b, a;
};

// One triangle in the top-left quadrant, clip-space +Y up: checks coverage,
// the clear, and that both backends put +Y at the top of the image.
void testTriangle(slag::Backend backend)
{
    TestInstance test(backend);
    slag::GraphicsDevice* device = test.firstDevice();
    REQUIRE(device);
    REQUIRE(static_cast<bool>(device->initialize({})));

    ShaderFiles vertexShader("Triangle", "vertexMain");
    ShaderFiles pixelShader("Triangle", "pixelMain");
    const slag::VertexAttribute attributes[] = {
        {.location = 0, .format = slag::PixelFormat::R32G32Float, .slot = 0, .offset = 0},
        {.location = 1, .format = slag::PixelFormat::R32G32B32A32Float, .slot = 0, .offset = 8}};
    const slag::VertexStepRate slots[] = {slag::VertexStepRate::PerVertex};
    const slag::PixelFormat colorFormats[] = {slag::PixelFormat::R8G8B8A8Unorm};
    slag::Result<slag::Pipeline*> pipeline =
        device->createGraphicsPipeline({.vertex = {.binaries = vertexShader.binaries, .entryPoint = "vertexMain"},
                                        .pixel = {.binaries = pixelShader.binaries, .entryPoint = "pixelMain"},
                                        .vertexInput = {.attributes = attributes, .slots = slots},
                                        .colorFormats = colorFormats,
                                        .debugName = "triangle"});
    REQUIRE(static_cast<bool>(pipeline));

    constexpr uint32_t size = 64;
    slag::Texture* target = device
                                ->createTexture2D({.format = slag::PixelFormat::R8G8B8A8Unorm,
                                                   .width = size,
                                                   .height = size,
                                                   .usage = slag::TextureUsage::RenderTarget})
                                .value();
    REQUIRE(target);
    slag::AttachmentView* view = device->createAttachmentView({.texture = target}).value();
    REQUIRE(view);

    const Vertex vertices[] = {{-1.0f, 1.0f, 1, 0, 0, 1}, {0.0f, 1.0f, 1, 0, 0, 1}, {-1.0f, 0.0f, 1, 0, 0, 1}};
    slag::Buffer* vertexBuffer = device
                                     ->createBuffer({.size = sizeof(vertices),
                                                     .placement = slag::Placement::automatic(slag::MemoryKind::Upload)})
                                     .value();
    REQUIRE(vertexBuffer);
    std::memcpy(vertexBuffer->mappedData(), vertices, sizeof(vertices));
    slag::CopyFootprint footprint = device->copyFootprint(target, 0);
    slag::Buffer* readback = device
                                 ->createBuffer({.size = footprint.size,
                                                 .placement = slag::Placement::automatic(slag::MemoryKind::Readback)})
                                 .value();
    REQUIRE(readback);

    slag::CommandBuffer* commandBuffer =
        device->createCommandBuffer({.queueType = slag::CommandQueueType::Graphics}).value();
    REQUIRE(commandBuffer);
    REQUIRE(static_cast<bool>(commandBuffer->begin()));
    slag::TextureBarrier toTarget = {.syncBefore = slag::BarrierSync::None,
                                     .syncAfter = slag::BarrierSync::RenderTarget,
                                     .accessAfter = slag::BarrierAccess::RenderTarget,
                                     .layoutBefore = slag::TextureLayout::Undefined,
                                     .layoutAfter = slag::TextureLayout::RenderTarget,
                                     .texture = target};
    commandBuffer->barrier({}, {}, {&toTarget, 1});
    const slag::ColorAttachment color = {.view = view,
                                         .loadOp = slag::LoadOp::Clear,
                                         .storeOp = slag::StoreOp::Store,
                                         .clearValue = {.color = {0.0f, 0.0f, 1.0f, 1.0f}}};
    commandBuffer->beginRendering({.colorAttachments = {&color, 1}});
    commandBuffer->bindPipeline(pipeline.value());
    const slag::VertexBufferBinding binding = {vertexBuffer, 0, sizeof(vertices), sizeof(Vertex)};
    commandBuffer->bindVertexBuffers(0, {&binding, 1});
    commandBuffer->draw(3, 1);
    commandBuffer->endRendering();
    slag::TextureBarrier toCopy = {.syncBefore = slag::BarrierSync::RenderTarget,
                                   .syncAfter = slag::BarrierSync::Copy,
                                   .accessBefore = slag::BarrierAccess::RenderTarget,
                                   .accessAfter = slag::BarrierAccess::CopySource,
                                   .layoutBefore = slag::TextureLayout::RenderTarget,
                                   .layoutAfter = slag::TextureLayout::CopySource,
                                   .texture = target};
    commandBuffer->barrier({}, {}, {&toCopy, 1});
    commandBuffer->copyTextureToBuffer({readback, 0, footprint.rowPitch}, {.texture = target}, size, size);
    REQUIRE(static_cast<bool>(commandBuffer->end()));

    slag::Semaphore* semaphore = device->createSemaphore({}).value();
    slag::SemaphoreValue done = {semaphore, 1};
    slag::CommandBuffer* commandBuffers[] = {commandBuffer};
    REQUIRE(static_cast<bool>(device->commandQueue(slag::CommandQueueType::Graphics)
                                  ->submit({.commandBuffers = commandBuffers, .signals = {&done, 1}})));
    REQUIRE(static_cast<bool>(done.semaphore->wait(done.value, 5'000'000'000)));

    auto pixel = [&](uint32_t x, uint32_t y) {
        const uint8_t* p = static_cast<const uint8_t*>(readback->mappedData()) + y * footprint.rowPitch + x * 4;
        return uint32_t(p[0]) | uint32_t(p[1]) << 8 | uint32_t(p[2]) << 16 | uint32_t(p[3]) << 24;
    };
    constexpr uint32_t red = 0xFF0000FF;
    constexpr uint32_t blue = 0xFFFF0000;
    CHECK(pixel(8, 8) == red);    // inside, top-left
    CHECK(pixel(56, 56) == blue); // bottom-right: cleared
    CHECK(pixel(8, 56) == blue);  // bottom-left: the triangle is at the top
    CHECK(pixel(56, 8) == blue);  // top-right

    device->destroy(semaphore);
    device->destroy(commandBuffer);
    device->destroy(readback);
    device->destroy(vertexBuffer);
    device->destroy(view);
    device->destroy(target);
    device->destroy(pipeline.value());
    device->shutdown();
    test.checkNoErrors();
}

// Submits one command buffer and waits for it.
void submitAndWait(slag::GraphicsDevice* device, slag::CommandBuffer* commandBuffer)
{
    slag::Semaphore* semaphore = device->createSemaphore({}).value();
    REQUIRE(semaphore);
    slag::SemaphoreValue done = {semaphore, 1};
    slag::CommandBuffer* commandBuffers[] = {commandBuffer};
    REQUIRE(static_cast<bool>(device->commandQueue(slag::CommandQueueType::Graphics)
                                  ->submit({.commandBuffers = commandBuffers, .signals = {&done, 1}})));
    REQUIRE(static_cast<bool>(done.semaphore->wait(done.value, 5'000'000'000)));
    device->destroy(semaphore);
}

// drawIndirectCount: four argument records, a GPU count of 3, two instances
// each. Checks draw IDs (firstInstance -> SV_StartInstanceLocation), that
// SV_InstanceID starts at 0, and that the count limits the draws.
void testDrawIds(slag::Backend backend)
{
    TestInstance test(backend);
    slag::GraphicsDevice* device = test.firstDevice();
    REQUIRE(device);
    REQUIRE(static_cast<bool>(device->initialize({})));

    ShaderFiles vertexShader("DrawId", "vertexMain");
    ShaderFiles pixelShader("DrawId", "pixelMain");
    const slag::PixelFormat colorFormats[] = {slag::PixelFormat::R8G8B8A8Unorm};
    slag::Pipeline* pipeline =
        device
            ->createGraphicsPipeline({.vertex = {.binaries = vertexShader.binaries, .entryPoint = "vertexMain"},
                                      .pixel = {.binaries = pixelShader.binaries, .entryPoint = "pixelMain"},
                                      .colorFormats = colorFormats})
            .value();
    REQUIRE(pipeline);

    constexpr uint32_t width = 64;
    constexpr uint32_t height = 32;
    slag::Texture* target = device
                                ->createTexture2D({.format = slag::PixelFormat::R8G8B8A8Unorm,
                                                   .width = width,
                                                   .height = height,
                                                   .usage = slag::TextureUsage::RenderTarget})
                                .value();
    slag::AttachmentView* view = device->createAttachmentView({.texture = target}).value();
    REQUIRE(view);

    // Arguments at 0, the count at 256.
    slag::Buffer* arguments =
        device->createBuffer({.size = 512, .placement = slag::Placement::automatic(slag::MemoryKind::Upload)}).value();
    REQUIRE(arguments);
    auto* draws = static_cast<slag::DrawArguments*>(arguments->mappedData());
    for (uint32_t i = 0; i < 4; ++i)
    {
        draws[i] = {.vertexCount = 6, .instanceCount = 2, .firstVertex = 0, .firstInstance = i};
    }
    *reinterpret_cast<uint32_t*>(static_cast<uint8_t*>(arguments->mappedData()) + 256) = 3;
    slag::CopyFootprint footprint = device->copyFootprint(target, 0);
    slag::Buffer* readback = device
                                 ->createBuffer({.size = footprint.size,
                                                 .placement = slag::Placement::automatic(slag::MemoryKind::Readback)})
                                 .value();
    REQUIRE(readback);

    slag::CommandBuffer* commandBuffer =
        device->createCommandBuffer({.queueType = slag::CommandQueueType::Graphics}).value();
    REQUIRE(static_cast<bool>(commandBuffer->begin()));
    slag::TextureBarrier toTarget = {.syncBefore = slag::BarrierSync::None,
                                     .syncAfter = slag::BarrierSync::RenderTarget,
                                     .accessAfter = slag::BarrierAccess::RenderTarget,
                                     .layoutBefore = slag::TextureLayout::Undefined,
                                     .layoutAfter = slag::TextureLayout::RenderTarget,
                                     .texture = target};
    slag::BufferBarrier toIndirect = {.syncBefore = slag::BarrierSync::None,
                                      .syncAfter = slag::BarrierSync::ExecuteIndirect,
                                      .accessAfter = slag::BarrierAccess::IndirectArgument,
                                      .buffer = arguments};
    commandBuffer->barrier({}, {&toIndirect, 1}, {&toTarget, 1});
    const slag::ColorAttachment color = {.view = view, .loadOp = slag::LoadOp::Clear};
    commandBuffer->beginRendering({.colorAttachments = {&color, 1}});
    commandBuffer->bindPipeline(pipeline);
    commandBuffer->drawIndirectCount(arguments, 0, arguments, 256, 4);
    commandBuffer->endRendering();
    slag::TextureBarrier toCopy = {.syncBefore = slag::BarrierSync::RenderTarget,
                                   .syncAfter = slag::BarrierSync::Copy,
                                   .accessBefore = slag::BarrierAccess::RenderTarget,
                                   .accessAfter = slag::BarrierAccess::CopySource,
                                   .layoutBefore = slag::TextureLayout::RenderTarget,
                                   .layoutAfter = slag::TextureLayout::CopySource,
                                   .texture = target};
    commandBuffer->barrier({}, {}, {&toCopy, 1});
    commandBuffer->copyTextureToBuffer({readback, 0, footprint.rowPitch}, {.texture = target}, width, height);
    REQUIRE(static_cast<bool>(commandBuffer->end()));
    submitAndWait(device, commandBuffer);

    // Cell centers: draws 0-2 drawn with their ID and instance; draw 3 not drawn.
    const auto* pixels = static_cast<const uint8_t*>(readback->mappedData());
    for (uint32_t draw = 0; draw < 4; ++draw)
    {
        for (uint32_t instance = 0; instance < 2; ++instance)
        {
            CAPTURE(draw);
            CAPTURE(instance);
            const uint8_t* p = pixels + (instance * 16 + 8) * footprint.rowPitch + (draw * 16 + 8) * 4;
            if (draw < 3)
            {
                CHECK(p[0] == (draw + 1) * 32);
                CHECK(p[1] == (instance + 1) * 64);
                CHECK(p[3] == 255);
            }
            else
            {
                CHECK(p[0] == 0);
                CHECK(p[3] == 0);
            }
        }
    }

    device->destroy(commandBuffer);
    device->destroy(readback);
    device->destroy(arguments);
    device->destroy(view);
    device->destroy(target);
    device->destroy(pipeline);
    device->shutdown();
    test.checkNoErrors();
}

slag::TextureBarrier transition(slag::Texture* texture, slag::TextureLayout before, slag::TextureLayout after)
{
    auto use = [](slag::TextureLayout layout, slag::BarrierSync& sync, slag::BarrierAccess& access) {
        switch (layout)
        {
        case slag::TextureLayout::RenderTarget:
            sync = slag::BarrierSync::RenderTarget;
            access = slag::BarrierAccess::RenderTarget;
            break;
        case slag::TextureLayout::ResolveSource:
            sync = slag::BarrierSync::Resolve;
            access = slag::BarrierAccess::ResolveSource;
            break;
        case slag::TextureLayout::ResolveDest:
            sync = slag::BarrierSync::Resolve;
            access = slag::BarrierAccess::ResolveDest;
            break;
        case slag::TextureLayout::CopySource:
            sync = slag::BarrierSync::Copy;
            access = slag::BarrierAccess::CopySource;
            break;
        default:
            sync = slag::BarrierSync::None;
            access = slag::BarrierAccess::NoAccess;
            break;
        }
    };
    slag::TextureBarrier barrier = {.layoutBefore = before, .layoutAfter = after, .texture = texture};
    use(before, barrier.syncBefore, barrier.accessBefore);
    use(after, barrier.syncAfter, barrier.accessAfter);
    return barrier;
}

// Shared setup for the triangle-based tests.
struct TriangleScene
{
    slag::GraphicsDevice* device = nullptr;
    ShaderFiles vertexShader{"Triangle", "vertexMain"};
    ShaderFiles pixelShader{"Triangle", "pixelMain"};
    slag::Buffer* vertices = nullptr;

    // Triangle 0 red in the top-left quadrant, triangle 1 green in the bottom-right.
    explicit TriangleScene(slag::GraphicsDevice* device)
        : device(device)
    {
        const Vertex data[] = {{-1.0f, 1.0f, 1, 0, 0, 1}, {0.0f, 1.0f, 1, 0, 0, 1},  {-1.0f, 0.0f, 1, 0, 0, 1},
                               {0.0f, -1.0f, 0, 1, 0, 1}, {1.0f, -1.0f, 0, 1, 0, 1}, {1.0f, 0.0f, 0, 1, 0, 1}};
        vertices = device
                       ->createBuffer(
                           {.size = sizeof(data), .placement = slag::Placement::automatic(slag::MemoryKind::Upload)})
                       .value();
        REQUIRE(vertices);
        std::memcpy(vertices->mappedData(), data, sizeof(data));
    }

    ~TriangleScene()
    {
        device->destroy(vertices);
    }

    slag::Pipeline* pipeline(uint32_t sampleCount)
    {
        const slag::VertexAttribute attributes[] = {
            {.location = 0, .format = slag::PixelFormat::R32G32Float, .slot = 0, .offset = 0},
            {.location = 1, .format = slag::PixelFormat::R32G32B32A32Float, .slot = 0, .offset = 8}};
        const slag::VertexStepRate slots[] = {slag::VertexStepRate::PerVertex};
        const slag::PixelFormat colorFormats[] = {slag::PixelFormat::R8G8B8A8Unorm};
        return device
            ->createGraphicsPipeline({.vertex = {.binaries = vertexShader.binaries, .entryPoint = "vertexMain"},
                                      .pixel = {.binaries = pixelShader.binaries, .entryPoint = "pixelMain"},
                                      .vertexInput = {.attributes = attributes, .slots = slots},
                                      .colorFormats = colorFormats,
                                      .sampleCount = sampleCount})
            .value();
    }

    void draw(slag::CommandBuffer* commandBuffer, slag::Pipeline* pipeline, uint32_t triangle)
    {
        commandBuffer->bindPipeline(pipeline);
        const slag::VertexBufferBinding binding = {vertices, 0, 6 * sizeof(Vertex), sizeof(Vertex)};
        commandBuffer->bindVertexBuffers(0, {&binding, 1});
        commandBuffer->draw(3, 1, triangle * 3);
    }
};

slag::Texture* renderTarget(slag::GraphicsDevice* device, uint32_t size, uint32_t sampleCount)
{
    slag::Texture* texture = device
                                 ->createTexture2D({.format = slag::PixelFormat::R8G8B8A8Unorm,
                                                    .width = size,
                                                    .height = size,
                                                    .sampleCount = sampleCount,
                                                    .usage = slag::TextureUsage::RenderTarget})
                                 .value();
    REQUIRE(texture);
    return texture;
}

// 4x MSAA resolved with resolveTexture: averaged pixels along the triangle's
// edge. (Render-pass resolves were cut in M7: D3D12 and Vulkan need the
// destination in different layouts, ADR 0049.)
void testResolves(slag::Backend backend)
{
    TestInstance test(backend);
    slag::GraphicsDevice* device = test.firstDevice();
    REQUIRE(device);
    REQUIRE(static_cast<bool>(device->initialize({})));
    {
        TriangleScene scene(device);
        slag::Pipeline* pipeline = scene.pipeline(4);
        REQUIRE(pipeline);
        constexpr uint32_t size = 64;
        slag::Texture* msaa = renderTarget(device, size, 4);
        slag::Texture* commandResolved = renderTarget(device, size, 1);
        slag::AttachmentView* msaaView = device->createAttachmentView({.texture = msaa}).value();
        REQUIRE(msaaView);
        slag::CopyFootprint footprint = device->copyFootprint(commandResolved, 0);
        slag::Buffer* readback =
            device
                ->createBuffer(
                    {.size = footprint.size, .placement = slag::Placement::automatic(slag::MemoryKind::Readback)})
                .value();
        REQUIRE(readback);

        slag::CommandBuffer* commandBuffer =
            device->createCommandBuffer({.queueType = slag::CommandQueueType::Graphics}).value();
        REQUIRE(static_cast<bool>(commandBuffer->begin()));
        slag::TextureBarrier start[] = {
            transition(msaa, slag::TextureLayout::Undefined, slag::TextureLayout::RenderTarget),
            transition(commandResolved, slag::TextureLayout::Undefined, slag::TextureLayout::ResolveDest)};
        commandBuffer->barrier({}, {}, start);
        slag::ColorAttachment color = {.view = msaaView,
                                       .loadOp = slag::LoadOp::Clear,
                                       .storeOp = slag::StoreOp::Store,
                                       .clearValue = {.color = {0.0f, 0.0f, 1.0f, 1.0f}}};
        commandBuffer->beginRendering({.colorAttachments = {&color, 1}});
        scene.draw(commandBuffer, pipeline, 0);
        commandBuffer->endRendering();
        slag::TextureBarrier toResolve =
            transition(msaa, slag::TextureLayout::RenderTarget, slag::TextureLayout::ResolveSource);
        commandBuffer->barrier({}, {}, {&toResolve, 1});
        commandBuffer->resolveTexture(commandResolved, 0, 0, msaa, 0);
        slag::TextureBarrier toCopy =
            transition(commandResolved, slag::TextureLayout::ResolveDest, slag::TextureLayout::CopySource);
        commandBuffer->barrier({}, {}, {&toCopy, 1});
        commandBuffer->copyTextureToBuffer({readback, 0, footprint.rowPitch}, {.texture = commandResolved}, size, size);
        REQUIRE(static_cast<bool>(commandBuffer->end()));
        submitAndWait(device, commandBuffer);

        const auto* a = static_cast<const uint8_t*>(readback->mappedData());
        CHECK(a[8 * footprint.rowPitch + 8 * 4] == 255);       // red inside
        CHECK(a[56 * footprint.rowPitch + 56 * 4 + 2] == 255); // blue outside
        uint32_t averaged = 0;
        for (uint32_t y = 0; y < size; ++y)
        {
            for (uint32_t x = 0; x < size; ++x)
            {
                uint8_t red = a[y * footprint.rowPitch + x * 4];
                averaged += red != 0 && red != 255 ? 1 : 0;
            }
        }
        CHECK(averaged > 0); // edge pixels mix the triangle and the clear color

        device->destroy(commandBuffer);
        device->destroy(readback);
        device->destroy(msaaView);
        device->destroy(msaa);
        device->destroy(commandResolved);
        device->destroy(pipeline);
    }
    device->shutdown();
    test.checkNoErrors();
}

// One render pass across two command buffers: cleared once, a triangle in each.
void testSplitPass(slag::Backend backend)
{
    TestInstance test(backend);
    slag::GraphicsDevice* device = test.firstDevice();
    REQUIRE(device);
    REQUIRE(static_cast<bool>(device->initialize({})));
    {
        TriangleScene scene(device);
        slag::Pipeline* pipeline = scene.pipeline(1);
        REQUIRE(pipeline);
        constexpr uint32_t size = 64;
        slag::Texture* target = renderTarget(device, size, 1);
        slag::AttachmentView* view = device->createAttachmentView({.texture = target}).value();
        slag::CopyFootprint footprint = device->copyFootprint(target, 0);
        slag::Buffer* readback =
            device
                ->createBuffer(
                    {.size = footprint.size, .placement = slag::Placement::automatic(slag::MemoryKind::Readback)})
                .value();
        REQUIRE(view);
        REQUIRE(readback);

        const slag::ColorAttachment color = {
            .view = view, .loadOp = slag::LoadOp::Clear, .clearValue = {.color = {0.0f, 0.0f, 1.0f, 1.0f}}};
        slag::CommandBuffer* first =
            device->createCommandBuffer({.queueType = slag::CommandQueueType::Graphics}).value();
        slag::CommandBuffer* second =
            device->createCommandBuffer({.queueType = slag::CommandQueueType::Graphics}).value();
        // A command buffer that resumed a pass can't copy (ADR 0046).
        slag::CommandBuffer* third =
            device->createCommandBuffer({.queueType = slag::CommandQueueType::Graphics}).value();
        REQUIRE(static_cast<bool>(first->begin()));
        slag::TextureBarrier toTarget =
            transition(target, slag::TextureLayout::Undefined, slag::TextureLayout::RenderTarget);
        first->barrier({}, {}, {&toTarget, 1});
        // A label may span the lists of a split render pass (ADR 0050).
        const float labelColor[4] = {0.2f, 0.6f, 1.0f, 1.0f};
        first->beginLabel("split pass", labelColor);
        first->beginRendering({.colorAttachments = {&color, 1}, .suspending = true});
        scene.draw(first, pipeline, 0);
        first->endRendering();
        REQUIRE(static_cast<bool>(first->end()));
        REQUIRE(static_cast<bool>(second->begin()));
        second->beginRendering({.colorAttachments = {&color, 1}, .resuming = true});
        second->insertLabel("second triangle");
        scene.draw(second, pipeline, 1);
        second->endRendering();
        second->endLabel();
        REQUIRE(static_cast<bool>(second->end()));
        REQUIRE(static_cast<bool>(third->begin()));
        slag::TextureBarrier toCopy =
            transition(target, slag::TextureLayout::RenderTarget, slag::TextureLayout::CopySource);
        third->barrier({}, {}, {&toCopy, 1});
        third->copyTextureToBuffer({readback, 0, footprint.rowPitch}, {.texture = target}, size, size);
        REQUIRE(static_cast<bool>(third->end()));

        slag::Semaphore* semaphore = device->createSemaphore({}).value();
        slag::SemaphoreValue done = {semaphore, 1};
        slag::CommandBuffer* commandBuffers[] = {first, second, third};
        REQUIRE(static_cast<bool>(device->commandQueue(slag::CommandQueueType::Graphics)
                                      ->submit({.commandBuffers = commandBuffers, .signals = {&done, 1}})));
        REQUIRE(static_cast<bool>(done.semaphore->wait(done.value, 5'000'000'000)));

        const auto* pixels = static_cast<const uint8_t*>(readback->mappedData());
        auto at = [&](uint32_t x, uint32_t y) {
            return pixels + y * footprint.rowPitch + x * 4;
        };
        CHECK(at(8, 8)[0] == 255);   // triangle 0, red
        CHECK(at(56, 56)[1] == 255); // triangle 1, green
        CHECK(at(56, 8)[2] == 255);  // cleared once, blue
        CHECK(at(8, 56)[2] == 255);

        device->destroy(semaphore);
        device->destroy(first);
        device->destroy(second);
        device->destroy(third);
        device->destroy(readback);
        device->destroy(view);
        device->destroy(target);
        device->destroy(pipeline);
    }
    device->shutdown();
    test.checkNoErrors();
}

// Multi-layer render passes (ADR 0021): a pass over all four layers clears
// them red, then a pass over layers 1 and 2 clears those green. Covers depth
// slices of a 3D texture (D3D12 FirstWSlice, Vulkan 2D-array-compatible
// views, Metal depthPlane) and array layers (Metal texture views).
void testLayeredClears(slag::Backend backend)
{
    TestInstance test(backend);
    slag::GraphicsDevice* device = test.firstDevice();
    REQUIRE(device);
    REQUIRE(static_cast<bool>(device->initialize({})));
    constexpr uint32_t size = 8;
    constexpr uint32_t layers = 4;
    for (bool volume : {true, false})
    {
        CAPTURE(volume);
        slag::Texture* target = volume ? device
                                             ->createTexture3D({.format = slag::PixelFormat::R8G8B8A8Unorm,
                                                                .width = size,
                                                                .height = size,
                                                                .depth = layers,
                                                                .usage = slag::TextureUsage::RenderTarget})
                                             .value()
                                       : device
                                             ->createTexture2DArray({.format = slag::PixelFormat::R8G8B8A8Unorm,
                                                                     .width = size,
                                                                     .height = size,
                                                                     .layerCount = layers,
                                                                     .usage = slag::TextureUsage::RenderTarget})
                                             .value();
        REQUIRE(target);
        slag::AttachmentView* all = device->createAttachmentView({.texture = target, .layerCount = layers}).value();
        slag::AttachmentView* middle =
            device->createAttachmentView({.texture = target, .baseLayer = 1, .layerCount = 2}).value();
        const slag::CopyFootprint footprint = device->copyFootprint(target, 0);
        const uint64_t layerSize = uint64_t(footprint.rowPitch) * footprint.rowCount;
        slag::Buffer* readback =
            device
                ->createBuffer(
                    {.size = layerSize * layers, .placement = slag::Placement::automatic(slag::MemoryKind::Readback)})
                .value();
        REQUIRE(all);
        REQUIRE(middle);
        REQUIRE(readback);

        slag::CommandBuffer* commandBuffer =
            device->createCommandBuffer({.queueType = slag::CommandQueueType::Graphics}).value();
        REQUIRE(commandBuffer);
        REQUIRE(static_cast<bool>(commandBuffer->begin()));
        slag::TextureBarrier toTarget =
            transition(target, slag::TextureLayout::Undefined, slag::TextureLayout::RenderTarget);
        commandBuffer->barrier({}, {}, {&toTarget, 1});
        const slag::ColorAttachment red = {
            .view = all, .loadOp = slag::LoadOp::Clear, .clearValue = {.color = {1.0f, 0.0f, 0.0f, 1.0f}}};
        commandBuffer->beginRendering({.colorAttachments = {&red, 1}});
        commandBuffer->endRendering();
        slag::TextureBarrier between =
            transition(target, slag::TextureLayout::RenderTarget, slag::TextureLayout::RenderTarget);
        commandBuffer->barrier({}, {}, {&between, 1});
        const slag::ColorAttachment green = {
            .view = middle, .loadOp = slag::LoadOp::Clear, .clearValue = {.color = {0.0f, 1.0f, 0.0f, 1.0f}}};
        commandBuffer->beginRendering({.colorAttachments = {&green, 1}});
        commandBuffer->endRendering();
        slag::TextureBarrier toCopy =
            transition(target, slag::TextureLayout::RenderTarget, slag::TextureLayout::CopySource);
        commandBuffer->barrier({}, {}, {&toCopy, 1});
        if (volume)
        {
            commandBuffer->copyTextureToBuffer({readback, 0, footprint.rowPitch}, {.texture = target}, size, size,
                                               layers);
        }
        else
        {
            for (uint32_t layer = 0; layer < layers; ++layer)
            {
                commandBuffer->copyTextureToBuffer({readback, layer * layerSize, footprint.rowPitch},
                                                   {.texture = target, .layer = layer}, size, size);
            }
        }
        REQUIRE(static_cast<bool>(commandBuffer->end()));
        submitAndWait(device, commandBuffer);

        const auto* bytes = static_cast<const uint8_t*>(readback->mappedData());
        for (uint32_t layer = 0; layer < layers; ++layer)
        {
            CAPTURE(layer);
            const bool isGreen = layer == 1 || layer == 2;
            for (uint32_t y : {0u, size - 1})
            {
                for (uint32_t x : {0u, size - 1})
                {
                    const uint8_t* p = bytes + layer * layerSize + y * footprint.rowPitch + x * 4;
                    CHECK(p[0] == (isGreen ? 0 : 255));
                    CHECK(p[1] == (isGreen ? 255 : 0));
                    CHECK(p[2] == 0);
                    CHECK(p[3] == 255);
                }
            }
        }

        device->destroy(commandBuffer);
        device->destroy(readback);
        device->destroy(middle);
        device->destroy(all);
        device->destroy(target);
    }
    device->shutdown();
    test.checkNoErrors();
}

// The depth bounds test (ADR 0040) compares the depth already stored at the
// pixel, not the fragment's: depth is cleared to 0.2 and triangles are drawn
// at 0.5. Bounds [0.6, 1] drop triangle 0; [0.1, 0.3] keep triangle 1 (a
// test of the fragment's depth would drop it). A pipeline without the test
// ignores the bounds.
void testDepthBounds(slag::Backend backend)
{
    TestInstance test(backend);
    slag::GraphicsDevice* device = test.firstDevice();
    REQUIRE(device);
    REQUIRE(static_cast<bool>(device->initialize({})));
    if (!device->capabilities().depthBounds)
    {
        MESSAGE("no depth bounds test on this device");
        device->shutdown();
        return;
    }
    {
        TriangleScene scene(device);
        const slag::VertexAttribute attributes[] = {
            {.location = 0, .format = slag::PixelFormat::R32G32Float, .slot = 0, .offset = 0},
            {.location = 1, .format = slag::PixelFormat::R32G32B32A32Float, .slot = 0, .offset = 8}};
        const slag::VertexStepRate slots[] = {slag::VertexStepRate::PerVertex};
        const slag::PixelFormat colorFormats[] = {slag::PixelFormat::R8G8B8A8Unorm};
        auto pipeline = [&](bool boundsTest) {
            return device
                ->createGraphicsPipeline(
                    {.vertex = {.binaries = scene.vertexShader.binaries, .entryPoint = "vertexMain"},
                     .pixel = {.binaries = scene.pixelShader.binaries, .entryPoint = "pixelMain"},
                     .vertexInput = {.attributes = attributes, .slots = slots},
                     .depthStencil = {.depthTest = true,
                                      .depthCompareOp = slag::CompareOp::Always,
                                      .depthBoundsTest = boundsTest},
                     .colorFormats = colorFormats,
                     .depthStencilFormat = slag::PixelFormat::D32Float})
                .value();
        };
        slag::Pipeline* bounded = pipeline(true);
        slag::Pipeline* unbounded = pipeline(false);
        REQUIRE(bounded);
        REQUIRE(unbounded);
        constexpr uint32_t size = 64;
        for (bool withTest : {true, false})
        {
            CAPTURE(withTest);
            slag::Texture* target = renderTarget(device, size, 1);
            slag::Texture* depth = device
                                       ->createTexture2D({.format = slag::PixelFormat::D32Float,
                                                          .width = size,
                                                          .height = size,
                                                          .usage = slag::TextureUsage::DepthStencil})
                                       .value();
            REQUIRE(depth);
            slag::AttachmentView* view = device->createAttachmentView({.texture = target}).value();
            slag::AttachmentView* depthView = device->createAttachmentView({.texture = depth}).value();
            slag::CopyFootprint footprint = device->copyFootprint(target, 0);
            slag::Buffer* readback =
                device
                    ->createBuffer(
                        {.size = footprint.size, .placement = slag::Placement::automatic(slag::MemoryKind::Readback)})
                    .value();
            REQUIRE((view && depthView && readback));

            slag::CommandBuffer* commandBuffer =
                device->createCommandBuffer({.queueType = slag::CommandQueueType::Graphics}).value();
            REQUIRE(static_cast<bool>(commandBuffer->begin()));
            const slag::TextureBarrier toTargets[] = {
                transition(target, slag::TextureLayout::Undefined, slag::TextureLayout::RenderTarget),
                {.syncBefore = slag::BarrierSync::None,
                 .syncAfter = slag::BarrierSync::DepthStencil,
                 .accessAfter = slag::BarrierAccess::DepthStencilWrite,
                 .layoutBefore = slag::TextureLayout::Undefined,
                 .layoutAfter = slag::TextureLayout::DepthStencilWrite,
                 .texture = depth}};
            commandBuffer->barrier({}, {}, toTargets);
            const slag::ColorAttachment color = {
                .view = view, .loadOp = slag::LoadOp::Clear, .clearValue = {.color = {0.0f, 0.0f, 1.0f, 1.0f}}};
            const slag::DepthStencilAttachment depthAttachment = {
                .view = depthView, .depthLoadOp = slag::LoadOp::Clear, .clearValue = {.depth = 0.2f}};
            commandBuffer->beginRendering(
                {.colorAttachments = {&color, 1}, .depthStencilAttachment = &depthAttachment});
            slag::Pipeline* used = withTest ? bounded : unbounded;
            commandBuffer->setDepthBounds(0.6f, 1.0f);
            scene.draw(commandBuffer, used, 0);
            commandBuffer->setDepthBounds(0.1f, 0.3f);
            scene.draw(commandBuffer, used, 1);
            commandBuffer->endRendering();
            slag::TextureBarrier toCopy =
                transition(target, slag::TextureLayout::RenderTarget, slag::TextureLayout::CopySource);
            commandBuffer->barrier({}, {}, {&toCopy, 1});
            commandBuffer->copyTextureToBuffer({readback, 0, footprint.rowPitch}, {.texture = target}, size, size);
            REQUIRE(static_cast<bool>(commandBuffer->end()));
            submitAndWait(device, commandBuffer);

            const auto* pixels = static_cast<const uint8_t*>(readback->mappedData());
            auto at = [&](uint32_t x, uint32_t y) {
                return pixels + y * footprint.rowPitch + x * 4;
            };
            CHECK(at(8, 8)[0] == (withTest ? 0 : 255)); // triangle 0: dropped only by the test
            CHECK(at(8, 8)[2] == (withTest ? 255 : 0));
            CHECK(at(56, 56)[1] == 255); // triangle 1: stored depth inside its bounds
            CHECK(at(56, 8)[2] == 255);  // cleared

            device->destroy(commandBuffer);
            device->destroy(readback);
            device->destroy(depthView);
            device->destroy(view);
            device->destroy(depth);
            device->destroy(target);
        }
        device->destroy(unbounded);
        device->destroy(bounded);
    }
    device->shutdown();
    test.checkNoErrors();
}

// Occlusion queries count exactly the samples drawn (ADR 0051): one around
// triangle 0, an empty one, and one around both triangles, checked against
// the pixels in the image.
void testOcclusion(slag::Backend backend)
{
    TestInstance test(backend);
    slag::GraphicsDevice* device = test.firstDevice();
    REQUIRE(device);
    REQUIRE(static_cast<bool>(device->initialize({})));
    {
        TriangleScene scene(device);
        slag::Pipeline* pipeline = scene.pipeline(1);
        REQUIRE(pipeline);
        constexpr uint32_t size = 64;
        slag::Texture* target = renderTarget(device, size, 1);
        slag::AttachmentView* view = device->createAttachmentView({.texture = target}).value();
        slag::QueryPool* pool =
            device->createQueryPool({.type = slag::QueryType::Occlusion, .count = 3, .debugName = "occlusion"}).value();
        slag::CopyFootprint footprint = device->copyFootprint(target, 0);
        slag::Buffer* readback =
            device
                ->createBuffer({.size = footprint.size + 3 * sizeof(uint64_t),
                                .placement = slag::Placement::automatic(slag::MemoryKind::Readback)})
                .value();
        REQUIRE((view && pool && readback));

        slag::CommandBuffer* commandBuffer =
            device->createCommandBuffer({.queueType = slag::CommandQueueType::Graphics}).value();
        REQUIRE(static_cast<bool>(commandBuffer->begin()));
        slag::TextureBarrier toTarget =
            transition(target, slag::TextureLayout::Undefined, slag::TextureLayout::RenderTarget);
        commandBuffer->barrier({}, {}, {&toTarget, 1});
        const slag::ColorAttachment color = {
            .view = view, .loadOp = slag::LoadOp::Clear, .clearValue = {.color = {0.0f, 0.0f, 1.0f, 1.0f}}};
        commandBuffer->beginRendering({.colorAttachments = {&color, 1}});
        commandBuffer->beginQuery(pool, 0);
        scene.draw(commandBuffer, pipeline, 0);
        commandBuffer->endQuery(pool, 0);
        commandBuffer->beginQuery(pool, 1);
        commandBuffer->endQuery(pool, 1);
        commandBuffer->beginQuery(pool, 2);
        scene.draw(commandBuffer, pipeline, 0);
        scene.draw(commandBuffer, pipeline, 1);
        commandBuffer->endQuery(pool, 2);
        commandBuffer->endRendering();
        commandBuffer->resolveQueries(pool, 0, 3, readback, footprint.size);
        slag::TextureBarrier toCopy =
            transition(target, slag::TextureLayout::RenderTarget, slag::TextureLayout::CopySource);
        commandBuffer->barrier({}, {}, {&toCopy, 1});
        commandBuffer->copyTextureToBuffer({readback, 0, footprint.rowPitch}, {.texture = target}, size, size);
        REQUIRE(static_cast<bool>(commandBuffer->end()));
        submitAndWait(device, commandBuffer);

        const auto* pixels = static_cast<const uint8_t*>(readback->mappedData());
        uint64_t red = 0;
        uint64_t green = 0;
        for (uint32_t y = 0; y < size; ++y)
        {
            for (uint32_t x = 0; x < size; ++x)
            {
                const uint8_t* pixel = pixels + y * footprint.rowPitch + x * 4;
                red += pixel[0] == 255 ? 1 : 0;
                green += pixel[1] == 255 ? 1 : 0;
            }
        }
        uint64_t counts[3] = {};
        std::memcpy(counts, pixels + footprint.size, sizeof(counts));
        MESSAGE("samples: " << counts[0] << ", " << counts[1] << ", " << counts[2] << "; pixels: " << red << " red, "
                            << green << " green");
        CHECK(red > 0);
        CHECK(counts[0] == red);
        CHECK(counts[1] == 0);
        CHECK(counts[2] == red + green);

        device->destroy(commandBuffer);
        device->destroy(readback);
        device->destroy(pool);
        device->destroy(view);
        device->destroy(target);
        device->destroy(pipeline);
    }
    device->shutdown();
    test.checkNoErrors();
}

// Read-only depth with writable stencil (open item 11): a depth-only
// pipeline tests depth (0.25 < 0.5 passes) without writing it, and replaces
// stencil with 7. The depth plane is in DepthStencilRead, stencil in
// DepthStencilWrite.
void testMixedDepthStencil(slag::Backend backend)
{
    TestInstance test(backend);
    slag::GraphicsDevice* device = test.firstDevice();
    REQUIRE(device);
    REQUIRE(static_cast<bool>(device->initialize({})));
    {
        ShaderFiles vertexShader("FullScreen", "vertexMain");
        slag::DepthStencilState depthStencil = {
            .depthTest = true, .depthWrite = false, .depthCompareOp = slag::CompareOp::Less, .stencilTest = true};
        depthStencil.front = {.passOp = slag::StencilOp::Replace, .compareOp = slag::CompareOp::Always};
        depthStencil.back = depthStencil.front;
        slag::Pipeline* pipeline =
            device
                ->createGraphicsPipeline({.vertex = {.binaries = vertexShader.binaries, .entryPoint = "vertexMain"},
                                          .depthStencil = depthStencil,
                                          .depthStencilFormat = slag::PixelFormat::D32FloatS8Uint})
                .value();
        REQUIRE(pipeline);
        constexpr uint32_t size = 32;
        slag::Texture* texture = device
                                     ->createTexture2D({.format = slag::PixelFormat::D32FloatS8Uint,
                                                        .width = size,
                                                        .height = size,
                                                        .usage = slag::TextureUsage::DepthStencil})
                                     .value();
        REQUIRE(texture);
        slag::AttachmentView* view = device->createAttachmentView({.texture = texture}).value();
        REQUIRE(view);
        slag::CopyFootprint depthFootprint = device->copyFootprint(texture, 0, slag::TexturePlane::Depth);
        slag::CopyFootprint stencilFootprint = device->copyFootprint(texture, 0, slag::TexturePlane::Stencil);
        uint64_t stencilOffset = (depthFootprint.size + 511) / 512 * 512;
        slag::Buffer* readback =
            device
                ->createBuffer({.size = stencilOffset + stencilFootprint.size,
                                .placement = slag::Placement::automatic(slag::MemoryKind::Readback)})
                .value();
        REQUIRE(readback);

        slag::CommandBuffer* commandBuffer =
            device->createCommandBuffer({.queueType = slag::CommandQueueType::Graphics}).value();
        REQUIRE(static_cast<bool>(commandBuffer->begin()));
        // Clear both planes in a writable pass, then switch depth to read-only.
        slag::TextureBarrier toWrite = {.syncBefore = slag::BarrierSync::None,
                                        .syncAfter = slag::BarrierSync::DepthStencil,
                                        .accessAfter = slag::BarrierAccess::DepthStencilWrite,
                                        .layoutBefore = slag::TextureLayout::Undefined,
                                        .layoutAfter = slag::TextureLayout::DepthStencilWrite,
                                        .texture = texture};
        commandBuffer->barrier({}, {}, {&toWrite, 1});
        slag::DepthStencilAttachment clearPass = {.view = view,
                                                  .depthLoadOp = slag::LoadOp::Clear,
                                                  .stencilLoadOp = slag::LoadOp::Clear,
                                                  .clearValue = {.depth = 0.5f, .stencil = 0}};
        commandBuffer->beginRendering({.depthStencilAttachment = &clearPass});
        commandBuffer->endRendering();
        slag::TextureBarrier depthToRead = {.syncBefore = slag::BarrierSync::DepthStencil,
                                            .syncAfter = slag::BarrierSync::DepthStencil,
                                            .accessBefore = slag::BarrierAccess::DepthStencilWrite,
                                            .accessAfter = slag::BarrierAccess::DepthStencilRead,
                                            .layoutBefore = slag::TextureLayout::DepthStencilWrite,
                                            .layoutAfter = slag::TextureLayout::DepthStencilRead,
                                            .texture = texture,
                                            .range = {.plane = slag::TexturePlane::Depth}};
        commandBuffer->barrier({}, {}, {&depthToRead, 1});
        slag::DepthStencilAttachment mixedPass = {.view = view, .readOnlyDepth = true};
        commandBuffer->beginRendering({.depthStencilAttachment = &mixedPass});
        commandBuffer->bindPipeline(pipeline);
        commandBuffer->setStencilReference(7);
        commandBuffer->draw(3, 1);
        commandBuffer->endRendering();
        slag::TextureBarrier toCopy[] = {{.syncBefore = slag::BarrierSync::DepthStencil,
                                          .syncAfter = slag::BarrierSync::Copy,
                                          .accessBefore = slag::BarrierAccess::DepthStencilRead,
                                          .accessAfter = slag::BarrierAccess::CopySource,
                                          .layoutBefore = slag::TextureLayout::DepthStencilRead,
                                          .layoutAfter = slag::TextureLayout::CopySource,
                                          .texture = texture,
                                          .range = {.plane = slag::TexturePlane::Depth}},
                                         {.syncBefore = slag::BarrierSync::DepthStencil,
                                          .syncAfter = slag::BarrierSync::Copy,
                                          .accessBefore = slag::BarrierAccess::DepthStencilWrite,
                                          .accessAfter = slag::BarrierAccess::CopySource,
                                          .layoutBefore = slag::TextureLayout::DepthStencilWrite,
                                          .layoutAfter = slag::TextureLayout::CopySource,
                                          .texture = texture,
                                          .range = {.plane = slag::TexturePlane::Stencil}}};
        commandBuffer->barrier({}, {}, toCopy);
        commandBuffer->copyTextureToBuffer({readback, 0, depthFootprint.rowPitch},
                                           {.texture = texture, .plane = slag::TexturePlane::Depth}, size, size);
        commandBuffer->copyTextureToBuffer({readback, stencilOffset, stencilFootprint.rowPitch},
                                           {.texture = texture, .plane = slag::TexturePlane::Stencil}, size, size);
        REQUIRE(static_cast<bool>(commandBuffer->end()));
        submitAndWait(device, commandBuffer);

        const auto* bytes = static_cast<const uint8_t*>(readback->mappedData());
        float depth = 0.0f;
        std::memcpy(&depth, bytes + 16 * depthFootprint.rowPitch + 16 * 4, 4);
        CHECK(depth == 0.5f);                                                   // not written
        CHECK(bytes[stencilOffset + 16 * stencilFootprint.rowPitch + 16] == 7); // replaced
        CHECK(bytes[stencilOffset + 0 * stencilFootprint.rowPitch + 0] == 7);

        device->destroy(commandBuffer);
        device->destroy(readback);
        device->destroy(view);
        device->destroy(texture);
        device->destroy(pipeline);
    }
    device->shutdown();
    test.checkNoErrors();
}

// Read-only depth tested and read by the shader in one draw (ADR 0049). The
// barrier comes straight after a depth write, so it can't be skipped, and
// names both accesses.
void testSampledReadOnlyDepth(slag::Backend backend)
{
    TestInstance test(backend);
    slag::GraphicsDevice* device = test.firstDevice();
    REQUIRE(device);
    REQUIRE(static_cast<bool>(device->initialize({})));
    {
        ShaderFiles vertexShader("FullScreen", "vertexMain");
        ShaderFiles pixelShader("DepthRead", "pixelMain");
        const slag::PixelFormat colorFormats[] = {slag::PixelFormat::R8G8B8A8Unorm};
        slag::Pipeline* pipeline =
            device
                ->createGraphicsPipeline(
                    {.vertex = {.binaries = vertexShader.binaries, .entryPoint = "vertexMain"},
                     .pixel = {.binaries = pixelShader.binaries, .entryPoint = "pixelMain"},
                     .depthStencil = {.depthTest = true, .depthWrite = false, .depthCompareOp = slag::CompareOp::Less},
                     .colorFormats = colorFormats,
                     .depthStencilFormat = slag::PixelFormat::D32Float})
                .value();
        REQUIRE(pipeline);
        constexpr uint32_t size = 32;
        slag::Texture* target = device
                                    ->createTexture2D({.format = slag::PixelFormat::R8G8B8A8Unorm,
                                                       .width = size,
                                                       .height = size,
                                                       .usage = slag::TextureUsage::RenderTarget})
                                    .value();
        REQUIRE(target);
        slag::Texture* depth = device
                                   ->createTexture2D({.format = slag::PixelFormat::D32Float,
                                                      .width = size,
                                                      .height = size,
                                                      .usage = slag::TextureUsage::DepthStencil})
                                   .value();
        REQUIRE(depth);
        slag::AttachmentView* targetView = device->createAttachmentView({.texture = target}).value();
        REQUIRE(targetView);
        slag::AttachmentView* depthView = device->createAttachmentView({.texture = depth}).value();
        REQUIRE(depthView);
        constexpr uint32_t depthSlot = 3;
        device->writeTexture(depthSlot, {.texture = depth});
        slag::CopyFootprint footprint = device->copyFootprint(target, 0);
        slag::Buffer* readback =
            device
                ->createBuffer(
                    {.size = footprint.size, .placement = slag::Placement::automatic(slag::MemoryKind::Readback)})
                .value();
        REQUIRE(readback);

        slag::CommandBuffer* commandBuffer =
            device->createCommandBuffer({.queueType = slag::CommandQueueType::Graphics}).value();
        REQUIRE(static_cast<bool>(commandBuffer->begin()));
        slag::TextureBarrier toWrite[] = {{.syncBefore = slag::BarrierSync::None,
                                           .syncAfter = slag::BarrierSync::RenderTarget,
                                           .accessAfter = slag::BarrierAccess::RenderTarget,
                                           .layoutBefore = slag::TextureLayout::Undefined,
                                           .layoutAfter = slag::TextureLayout::RenderTarget,
                                           .texture = target},
                                          {.syncBefore = slag::BarrierSync::None,
                                           .syncAfter = slag::BarrierSync::DepthStencil,
                                           .accessAfter = slag::BarrierAccess::DepthStencilWrite,
                                           .layoutBefore = slag::TextureLayout::Undefined,
                                           .layoutAfter = slag::TextureLayout::DepthStencilWrite,
                                           .texture = depth}};
        commandBuffer->barrier({}, {}, toWrite);
        slag::DepthStencilAttachment clearPass = {
            .view = depthView, .depthLoadOp = slag::LoadOp::Clear, .clearValue = {.depth = 0.6f}};
        commandBuffer->beginRendering({.depthStencilAttachment = &clearPass});
        commandBuffer->endRendering();
        slag::TextureBarrier depthToRead = {
            .syncBefore = slag::BarrierSync::DepthStencil,
            .syncAfter = slag::BarrierSync::DepthStencil | slag::BarrierSync::PixelShading,
            .accessBefore = slag::BarrierAccess::DepthStencilWrite,
            .accessAfter = slag::BarrierAccess::DepthStencilRead | slag::BarrierAccess::ShaderRead,
            .layoutBefore = slag::TextureLayout::DepthStencilWrite,
            .layoutAfter = slag::TextureLayout::DepthStencilRead,
            .texture = depth};
        commandBuffer->barrier({}, {}, {&depthToRead, 1});
        const slag::ColorAttachment color = {.view = targetView,
                                             .loadOp = slag::LoadOp::Clear,
                                             .storeOp = slag::StoreOp::Store,
                                             .clearValue = {.color = {0.0f, 0.0f, 0.0f, 1.0f}}};
        slag::DepthStencilAttachment readPass = {.view = depthView, .readOnlyDepth = true};
        commandBuffer->beginRendering({.colorAttachments = {&color, 1}, .depthStencilAttachment = &readPass});
        commandBuffer->bindPipeline(pipeline);
        commandBuffer->pushConstants(&depthSlot, sizeof(depthSlot));
        commandBuffer->draw(3, 1);
        commandBuffer->endRendering();
        slag::TextureBarrier toCopy = {.syncBefore = slag::BarrierSync::RenderTarget,
                                       .syncAfter = slag::BarrierSync::Copy,
                                       .accessBefore = slag::BarrierAccess::RenderTarget,
                                       .accessAfter = slag::BarrierAccess::CopySource,
                                       .layoutBefore = slag::TextureLayout::RenderTarget,
                                       .layoutAfter = slag::TextureLayout::CopySource,
                                       .texture = target};
        commandBuffer->barrier({}, {}, {&toCopy, 1});
        commandBuffer->copyTextureToBuffer({readback, 0, footprint.rowPitch}, {.texture = target}, size, size);
        REQUIRE(static_cast<bool>(commandBuffer->end()));
        submitAndWait(device, commandBuffer);

        const auto* pixels = static_cast<const uint8_t*>(readback->mappedData());
        uint32_t wrong = 0;
        for (uint32_t y = 0; y < size; ++y)
        {
            for (uint32_t x = 0; x < size; ++x)
            {
                wrong += pixels[y * footprint.rowPitch + x * 4] == 153 ? 0 : 1; // 0.6
            }
        }
        CHECK(wrong == 0);

        device->destroy(commandBuffer);
        device->destroy(readback);
        device->destroy(depthView);
        device->destroy(targetView);
        device->destroy(depth);
        device->destroy(target);
        device->destroy(pipeline);
    }
    device->shutdown();
    test.checkNoErrors();
}

// Discard (ADR 0034): a full-screen triangle whose pixel shader discards
// the left half. Vulkan needs shaderDemoteToHelperInvocation for Slang's
// discard; checkNoErrors catches its absence.
void testDiscard(slag::Backend backend)
{
    TestInstance test(backend);
    slag::GraphicsDevice* device = test.firstDevice();
    REQUIRE(device);
    REQUIRE(static_cast<bool>(device->initialize({})));
    {
        ShaderFiles vertexShader("FullScreen", "vertexMain");
        ShaderFiles pixelShader("Discard", "pixelMain");
        const slag::PixelFormat colorFormats[] = {slag::PixelFormat::R8G8B8A8Unorm};
        slag::Pipeline* pipeline =
            device
                ->createGraphicsPipeline({.vertex = {.binaries = vertexShader.binaries, .entryPoint = "vertexMain"},
                                          .pixel = {.binaries = pixelShader.binaries, .entryPoint = "pixelMain"},
                                          .colorFormats = colorFormats,
                                          .debugName = "discard"})
                .value();
        REQUIRE(pipeline);
        constexpr uint32_t size = 32;
        slag::Texture* target = device
                                    ->createTexture2D({.format = slag::PixelFormat::R8G8B8A8Unorm,
                                                       .width = size,
                                                       .height = size,
                                                       .usage = slag::TextureUsage::RenderTarget})
                                    .value();
        REQUIRE(target);
        slag::AttachmentView* view = device->createAttachmentView({.texture = target}).value();
        REQUIRE(view);
        slag::CopyFootprint footprint = device->copyFootprint(target, 0);
        slag::Buffer* readback =
            device
                ->createBuffer(
                    {.size = footprint.size, .placement = slag::Placement::automatic(slag::MemoryKind::Readback)})
                .value();
        REQUIRE(readback);

        slag::CommandBuffer* commandBuffer =
            device->createCommandBuffer({.queueType = slag::CommandQueueType::Graphics}).value();
        REQUIRE(static_cast<bool>(commandBuffer->begin()));
        slag::TextureBarrier toTarget = {.syncBefore = slag::BarrierSync::None,
                                         .syncAfter = slag::BarrierSync::RenderTarget,
                                         .accessAfter = slag::BarrierAccess::RenderTarget,
                                         .layoutBefore = slag::TextureLayout::Undefined,
                                         .layoutAfter = slag::TextureLayout::RenderTarget,
                                         .texture = target};
        commandBuffer->barrier({}, {}, {&toTarget, 1});
        const slag::ColorAttachment color = {.view = view,
                                             .loadOp = slag::LoadOp::Clear,
                                             .storeOp = slag::StoreOp::Store,
                                             .clearValue = {.color = {0.0f, 0.0f, 0.0f, 1.0f}}};
        commandBuffer->beginRendering({.colorAttachments = {&color, 1}});
        commandBuffer->bindPipeline(pipeline);
        commandBuffer->draw(3, 1);
        commandBuffer->endRendering();
        slag::TextureBarrier toCopy = {.syncBefore = slag::BarrierSync::RenderTarget,
                                       .syncAfter = slag::BarrierSync::Copy,
                                       .accessBefore = slag::BarrierAccess::RenderTarget,
                                       .accessAfter = slag::BarrierAccess::CopySource,
                                       .layoutBefore = slag::TextureLayout::RenderTarget,
                                       .layoutAfter = slag::TextureLayout::CopySource,
                                       .texture = target};
        commandBuffer->barrier({}, {}, {&toCopy, 1});
        commandBuffer->copyTextureToBuffer({readback, 0, footprint.rowPitch}, {.texture = target}, size, size);
        REQUIRE(static_cast<bool>(commandBuffer->end()));
        submitAndWait(device, commandBuffer);

        const auto* pixels = static_cast<const uint8_t*>(readback->mappedData());
        uint32_t wrong = 0;
        for (uint32_t y = 0; y < size; ++y)
        {
            for (uint32_t x = 0; x < size; ++x)
            {
                const uint8_t expected = x < 16 ? 0 : 255;
                wrong += pixels[y * footprint.rowPitch + x * 4] == expected ? 0 : 1;
            }
        }
        CHECK(wrong == 0);

        device->destroy(commandBuffer);
        device->destroy(readback);
        device->destroy(view);
        device->destroy(target);
        device->destroy(pipeline);
    }
    device->shutdown();
    test.checkNoErrors();
}

} // namespace

#ifdef SLAG_BACKEND_VULKAN
TEST_CASE("Vulkan: read-only depth with writable stencil")
{
    testMixedDepthStencil(slag::Backend::Vulkan);
}
#endif

#ifdef SLAG_BACKEND_D3D12
TEST_CASE("D3D12: read-only depth with writable stencil")
{
    testMixedDepthStencil(slag::Backend::D3D12);
}
#endif

#ifdef SLAG_BACKEND_METAL
TEST_CASE("Metal: read-only depth with writable stencil")
{
    testMixedDepthStencil(slag::Backend::Metal);
}
#endif

#ifdef SLAG_BACKEND_VULKAN
TEST_CASE("Vulkan: read-only depth tested and read by a shader")
{
    testSampledReadOnlyDepth(slag::Backend::Vulkan);
}
#endif

#ifdef SLAG_BACKEND_D3D12
TEST_CASE("D3D12: read-only depth tested and read by a shader")
{
    testSampledReadOnlyDepth(slag::Backend::D3D12);
}
#endif

#ifdef SLAG_BACKEND_METAL
TEST_CASE("Metal: read-only depth tested and read by a shader")
{
    testSampledReadOnlyDepth(slag::Backend::Metal);
}
#endif

#ifdef SLAG_BACKEND_VULKAN
TEST_CASE("Vulkan: MSAA resolves with resolveTexture")
{
    testResolves(slag::Backend::Vulkan);
}

TEST_CASE("Vulkan: a render pass split across two command buffers")
{
    testSplitPass(slag::Backend::Vulkan);
}
#endif

#ifdef SLAG_BACKEND_D3D12
TEST_CASE("D3D12: MSAA resolves with resolveTexture")
{
    testResolves(slag::Backend::D3D12);
}

TEST_CASE("D3D12: a render pass split across two command buffers")
{
    testSplitPass(slag::Backend::D3D12);
}
#endif

#ifdef SLAG_BACKEND_METAL
TEST_CASE("Metal: MSAA resolves with resolveTexture")
{
    testResolves(slag::Backend::Metal);
}

TEST_CASE("Metal: a render pass split across two command buffers")
{
    testSplitPass(slag::Backend::Metal);
}
#endif

#ifdef SLAG_BACKEND_VULKAN
TEST_CASE("Vulkan: indirect draws with a GPU count and draw IDs")
{
    testDrawIds(slag::Backend::Vulkan);
}
#endif

#ifdef SLAG_BACKEND_D3D12
TEST_CASE("D3D12: indirect draws with a GPU count and draw IDs")
{
    testDrawIds(slag::Backend::D3D12);
}
#endif

#ifdef SLAG_BACKEND_VULKAN
TEST_CASE("Vulkan: a triangle renders with +Y up into a cleared target")
{
    testTriangle(slag::Backend::Vulkan);
}

TEST_CASE("Vulkan: discarded pixels write nothing")
{
    testDiscard(slag::Backend::Vulkan);
}
#endif

#ifdef SLAG_BACKEND_D3D12
TEST_CASE("D3D12: a triangle renders with +Y up into a cleared target")
{
    testTriangle(slag::Backend::D3D12);
}

TEST_CASE("D3D12: discarded pixels write nothing")
{
    testDiscard(slag::Backend::D3D12);
}
#endif

#ifdef SLAG_BACKEND_METAL
TEST_CASE("Metal: a triangle renders with +Y up into a cleared target")
{
    testTriangle(slag::Backend::Metal);
}

TEST_CASE("Metal: discarded pixels write nothing")
{
    testDiscard(slag::Backend::Metal);
}
#endif

#ifdef SLAG_BACKEND_VULKAN
TEST_CASE("Vulkan: occlusion queries count the samples drawn")
{
    testOcclusion(slag::Backend::Vulkan);
}
#endif

#ifdef SLAG_BACKEND_D3D12
TEST_CASE("D3D12: occlusion queries count the samples drawn")
{
    testOcclusion(slag::Backend::D3D12);
}
#endif

#ifdef SLAG_BACKEND_VULKAN
TEST_CASE("Vulkan: multi-layer passes clear 3D slices and array layers")
{
    testLayeredClears(slag::Backend::Vulkan);
}
#endif

#ifdef SLAG_BACKEND_D3D12
TEST_CASE("D3D12: multi-layer passes clear 3D slices and array layers")
{
    testLayeredClears(slag::Backend::D3D12);
}
#endif

#ifdef SLAG_BACKEND_METAL
TEST_CASE("Metal: multi-layer passes clear 3D slices and array layers")
{
    testLayeredClears(slag::Backend::Metal);
}
#endif

#ifdef SLAG_BACKEND_METAL
TEST_CASE("Metal: occlusion queries count the samples drawn")
{
    testOcclusion(slag::Backend::Metal);
}
#endif

#ifdef SLAG_BACKEND_VULKAN
TEST_CASE("Vulkan: the depth bounds test compares the stored depth")
{
    testDepthBounds(slag::Backend::Vulkan);
}
#endif

#ifdef SLAG_BACKEND_D3D12
TEST_CASE("D3D12: the depth bounds test compares the stored depth")
{
    testDepthBounds(slag::Backend::D3D12);
}
#endif

#ifdef SLAG_BACKEND_METAL
TEST_CASE("Metal: the depth bounds test compares the stored depth")
{
    testDepthBounds(slag::Backend::Metal);
}
#endif
