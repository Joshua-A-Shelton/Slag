// Buffer data layouts (ADR 0034): every leaf of each type group in
// tests/shaders/Layout*.slang, read through each path a shader has to buffer
// data, must come from the offset D3D12's rules give it, on every backend.
//
// The source buffer holds a pattern: 32-bit word i is the float i + 1, so a
// value read back names the word it came from. Bool leaves read as 1, except
// through a structured buffer store, which copies the source word.

#include "BufferLayoutTables.h"
#include "TestDevice.h"

#include <slag/Buffer.h>
#include <slag/CommandBuffer.h>
#include <slag/Descriptors.h>
#include <slag/GraphicsDevice.h>
#include <slag/Pipeline.h>
#include <slag/Semaphore.h>

#include <cstdint>
#include <cstring>
#include <fstream>
#include <initializer_list>
#include <iterator>
#include <string>
#include <vector>

namespace {

std::vector<char> readFile(const std::string& path)
{
    std::ifstream file(path, std::ios::binary);
    return {std::istreambuf_iterator<char>(file), std::istreambuf_iterator<char>()};
}

// The paths, as Layout*.slang numbers them.
enum class Path : uint32_t
{
    HeapLeaves,
    HeapCopy,
    RootLeaves,
    RootCopy,
    StructuredLeaves,
    StructuredCopy,
    ByteAddressLoad,
    PushLeaves,
    PushCopy,
    StructuredStore,
    ByteAddressStore,
};
constexpr uint32_t pathCount = 11;
const char* const pathNames[pathCount] = {
    "heap constant buffer, leaf by leaf", "heap constant buffer, copied whole",
    "root constant buffer, leaf by leaf", "root constant buffer, copied whole",
    "structured buffer, leaf by leaf",    "structured buffer, copied whole",
    "byte address buffer Load<T>",        "push constants, leaf by leaf",
    "push constants, copied whole",       "structured buffer store",
    "byte address buffer Store<T>",
};

bool available(const layout::Group& group, Path path)
{
    if (path == Path::HeapCopy)
    {
        return !group.hasAggregates; // invalid SPIR-V: LayoutKnownFailure*.slang
    }
    if (path == Path::PushLeaves || path == Path::PushCopy)
    {
        return group.fitsPushConstants;
    }
    return true;
}

bool named(const layout::Group& group, std::initializer_list<const char*> names)
{
    for (const char* name : names)
    {
        if (std::strcmp(group.name, name) == 0)
        {
            return true;
        }
    }
    return false;
}

constexpr uint32_t nvidiaVendorId = 0x10DE;

// Known failures (ADR 0034), checked with WARN so a fix shows up as the
// warnings going away. Null when the path must be right.
const char* knownIssue(slag::Backend backend, uint32_t vendorId, const layout::Group& group, Path path)
{
    if (named(group, {"RowMajorArrays"}))
    {
        return "Slang drops row_major on arrays of matrices (shader-slang/slang#13390)";
    }
    if (backend == slag::Backend::Metal && !named(group, {"Portable"}))
    {
        switch (path)
        {
        case Path::HeapLeaves:
        case Path::HeapCopy:
        case Path::RootLeaves:
        case Path::RootCopy:
        case Path::PushLeaves:
        case Path::PushCopy:
            return "Metal lays out constant buffers and push constants differently (ADR 0034)";
        case Path::ByteAddressLoad:
        case Path::ByteAddressStore:
            if (named(group, {"Scalars", "Vectors", "Arrays", "ArraysInStructs"}))
            {
                return "left out on Metal: Slang casts bools and arrays there (shader-slang/slang#14157)";
            }
            break;
        default:
            if (named(group, {"Scalars", "Vectors"}))
            {
                return "a bool takes 1 byte on Metal (ADR 0034)";
            }
            break;
        }
    }
    const bool vulkan = backend == slag::Backend::Vulkan;
    const bool heap = path == Path::HeapLeaves || path == Path::HeapCopy;
    if (vulkan && heap && named(group, {"Matrices", "RowMajor", "MatrixArrays", "Portable"}))
    {
        return "heap constant buffer matrices read wrong on Vulkan (shader-slang/slang#14541)";
    }
    const bool structured =
        path == Path::StructuredLeaves || path == Path::StructuredCopy || path == Path::StructuredStore;
    if (vulkan && vendorId == nvidiaVendorId && structured &&
        named(group, {"Arrays", "Structs", "NestedStructs", "StructArrays", "Portable"}))
    {
        return "NVIDIA Vulkan places struct and array members of structured buffer elements at offset 0";
    }
    return nullptr;
}

constexpr uint32_t sourceSize = 4096;
constexpr uint32_t regionSize = 1024; // per path, in the output buffer
constexpr uint32_t byteAddressBase = 16;
constexpr uint32_t pushHeader = 16; // path, src, dst, out

uint32_t patternWord(uint32_t byteOffset)
{
    float value = static_cast<float>(byteOffset / 4 + 1);
    uint32_t word;
    std::memcpy(&word, &value, 4);
    return word;
}

// The byte offset a pattern word came from, or -1.
int64_t sourceOffset(uint32_t word)
{
    float value;
    std::memcpy(&value, &word, 4);
    if (!(value >= 1.0f && value <= 65536.0f) || value != static_cast<float>(static_cast<uint32_t>(value)))
    {
        return -1;
    }
    return (static_cast<int64_t>(value) - 1) * 4;
}

std::string describe(uint32_t word)
{
    int64_t offset = sourceOffset(word);
    return offset < 0 ? "0x" + std::to_string(word) + " (not from the source)" : "byte " + std::to_string(offset);
}

void testGroup(slag::Backend backend, const layout::Group& group)
{
    const std::string groupName = group.name;
    INFO("group ", groupName);
    TestInstance test(backend);
    slag::GraphicsDevice* device = test.firstDevice();
    REQUIRE(device);
    if (std::strcmp(group.name, "Matrices") == 0 && skipForArm64Warp(device))
    {
        return;
    }
    REQUIRE(static_cast<bool>(device->initialize({})));

    const std::string base = std::string(SLAG_SHADER_DIR "/Layout") + group.name + ".computeMain";
    std::vector<char> spirv = readFile(base + ".spv");
    std::vector<char> dxil = readFile(base + ".dxil");
    std::vector<char> metal = readFile(base + ".slagmetal");
    std::vector<slag::ShaderBinary> binaries;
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
    slag::Pipeline* pipeline =
        device->createComputePipeline({.compute = {.binaries = binaries, .entryPoint = "computeMain"}}).value();
    REQUIRE(pipeline);

    auto buffer = [&](uint64_t size, slag::MemoryKind kind) {
        return device->createBuffer({.size = size, .placement = slag::Placement::automatic(kind)}).value();
    };
    slag::Buffer* source = buffer(sourceSize, slag::MemoryKind::Upload);
    slag::Buffer* output = buffer(pathCount * regionSize, slag::MemoryKind::GpuOnly);
    slag::Buffer* stored = buffer(2 * regionSize, slag::MemoryKind::GpuOnly); // the two store paths
    slag::Buffer* readback = buffer(pathCount * regionSize + 2 * regionSize, slag::MemoryKind::Readback);
    REQUIRE(source);
    REQUIRE(output);
    REQUIRE(stored);
    REQUIRE(readback);
    auto* words = static_cast<uint32_t*>(source->mappedData());
    for (uint32_t i = 0; i < sourceSize / 4; ++i)
    {
        words[i] = patternWord(i * 4);
    }

    // Each kind of view of the source gets its own slot.
    enum Slot : uint32_t
    {
        ConstantSlot = 50,
        StructuredSlot,
        RawSlot,
        StructuredStoreSlot,
        RawStoreSlot,
        OutputSlot, // pathCount slots, one region each
    };
    device->writeConstantBuffer(ConstantSlot, {.address = source->gpuAddress(), .size = 1024});
    device->writeStructuredBuffer(StructuredSlot,
                                  {.buffer = source, .offset = 0, .count = 2, .stride = group.structuredSize});
    device->writeRawBuffer(RawSlot, {.buffer = source, .offset = 0, .size = sourceSize});
    device->writeRWStructuredBuffer(StructuredStoreSlot,
                                    {.buffer = stored, .offset = 0, .count = 2, .stride = group.structuredSize});
    device->writeRWRawBuffer(RawStoreSlot, {.buffer = stored, .offset = regionSize, .size = regionSize});
    for (uint32_t path = 0; path < pathCount; ++path)
    {
        device->writeRWRawBuffer(OutputSlot + path,
                                 {.buffer = output, .offset = path * regionSize, .size = regionSize});
    }

    slag::CommandBuffer* commandBuffer =
        device->createCommandBuffer({.queueType = slag::CommandQueueType::Compute}).value();
    REQUIRE(commandBuffer);
    REQUIRE(static_cast<bool>(commandBuffer->begin()));
    commandBuffer->bindPipeline(pipeline);
    commandBuffer->setConstantBuffer(source->gpuAddress(), 1024);
    for (uint32_t index = 0; index < pathCount; ++index)
    {
        const Path path = static_cast<Path>(index);
        if (!available(group, path))
        {
            continue;
        }
        uint32_t src = ConstantSlot;
        if (path == Path::StructuredLeaves || path == Path::StructuredCopy || path == Path::StructuredStore)
        {
            src = StructuredSlot;
        }
        else if (path == Path::ByteAddressLoad || path == Path::ByteAddressStore)
        {
            src = RawSlot;
        }
        const uint32_t dst = path == Path::ByteAddressStore ? RawStoreSlot : StructuredStoreSlot;
        // The push block: the header, then the pattern where the group's
        // data sits (from byte 16), so leaves read words as from the source.
        uint32_t push[32] = {};
        for (uint32_t i = 0; i < 32; ++i)
        {
            push[i] = patternWord(i * 4);
        }
        push[0] = index;
        push[1] = src;
        push[2] = dst;
        push[3] = OutputSlot + index;
        // All 128 bytes, so a group Slang lays out larger than D3D12's rules
        // (RowMajorArrays) still reads only pushed data.
        commandBuffer->pushConstants(push, sizeof(push));
        commandBuffer->dispatch(1, 1, 1);
    }
    slag::BufferBarrier toCopy[] = {{.syncBefore = slag::BarrierSync::ComputeShading,
                                     .syncAfter = slag::BarrierSync::Copy,
                                     .accessBefore = slag::BarrierAccess::ShaderWrite,
                                     .accessAfter = slag::BarrierAccess::CopySource,
                                     .buffer = output},
                                    {.syncBefore = slag::BarrierSync::ComputeShading,
                                     .syncAfter = slag::BarrierSync::Copy,
                                     .accessBefore = slag::BarrierAccess::ShaderWrite,
                                     .accessAfter = slag::BarrierAccess::CopySource,
                                     .buffer = stored}};
    commandBuffer->barrier({}, toCopy);
    commandBuffer->copyBuffer(readback, 0, output, 0, pathCount * regionSize);
    commandBuffer->copyBuffer(readback, pathCount * regionSize, stored, 0, 2 * regionSize);
    REQUIRE(static_cast<bool>(commandBuffer->end()));
    slag::Semaphore* semaphore = device->createSemaphore({}).value();
    slag::SemaphoreValue done = {semaphore, 1};
    slag::CommandBuffer* commandBuffers[] = {commandBuffer};
    REQUIRE(static_cast<bool>(device->commandQueue(slag::CommandQueueType::Compute)
                                  ->submit({.commandBuffers = commandBuffers, .signals = {&done, 1}})));
    REQUIRE(static_cast<bool>(done.semaphore->wait(done.value, 5'000'000'000)));

    const auto* results = static_cast<const uint32_t*>(readback->mappedData());
    const uint32_t* storedWords = results + pathCount * regionSize / 4;
    for (uint32_t index = 0; index < pathCount; ++index)
    {
        const Path path = static_cast<Path>(index);
        if (!available(group, path))
        {
            continue;
        }
        const std::string pathName = pathNames[index];
        INFO("path: ", pathName);
        const char* issue = knownIssue(backend, device->info().vendorId, group, path);
        uint32_t wrong = 0;
        std::string first;
        for (uint32_t i = 0; i < group.leafCount; ++i)
        {
            const layout::Leaf& leaf = group.leaves[i];
            uint32_t expectedOffset = 0;
            uint32_t actual = 0;
            switch (path)
            {
            case Path::HeapLeaves:
            case Path::HeapCopy:
            case Path::RootLeaves:
            case Path::RootCopy:
                expectedOffset = leaf.constantOffset;
                actual = results[index * regionSize / 4 + i];
                break;
            case Path::PushLeaves:
            case Path::PushCopy:
                expectedOffset = pushHeader + leaf.constantOffset;
                actual = results[index * regionSize / 4 + i];
                break;
            case Path::StructuredLeaves:
            case Path::StructuredCopy:
                expectedOffset = group.structuredSize + leaf.structuredOffset;
                actual = results[index * regionSize / 4 + i];
                break;
            case Path::ByteAddressLoad:
                expectedOffset = byteAddressBase + leaf.structuredOffset;
                actual = results[index * regionSize / 4 + i];
                break;
            case Path::StructuredStore: // element 1, as read
                expectedOffset = group.structuredSize + leaf.structuredOffset;
                actual = storedWords[expectedOffset / 4];
                break;
            case Path::ByteAddressStore:
                expectedOffset = byteAddressBase + leaf.structuredOffset;
                actual = storedWords[(regionSize + expectedOffset) / 4];
                break;
            }
            const uint32_t expected = leaf.kind == layout::Kind::Bool ? 1u : patternWord(expectedOffset);
            // Copying a structured element moves a bool's 32-bit word
            // unchanged on both backends, so the store keeps the source word.
            const bool storedBoolWord = leaf.kind == layout::Kind::Bool && path == Path::StructuredStore &&
                                        actual == patternWord(expectedOffset);
            if (actual != expected && !storedBoolWord)
            {
                if (wrong++ == 0)
                {
                    first = std::string(leaf.name) + ": expected " +
                            (leaf.kind == layout::Kind::Bool ? std::string("1") : describe(expected)) + ", read " +
                            (leaf.kind == layout::Kind::Bool ? std::to_string(actual) : describe(actual));
                }
            }
        }
        INFO(wrong, " of ", group.leafCount, " leaves wrong; first ", first);
        if (issue)
        {
            const std::string issueText = issue;
            INFO("known issue: ", issueText);
            WARN(wrong == 0);
        }
        else
        {
            CHECK(wrong == 0);
        }
    }

    device->destroy(semaphore);
    device->destroy(commandBuffer);
    device->destroy(source);
    device->destroy(output);
    device->destroy(stored);
    device->destroy(readback);
    device->destroy(pipeline);
    device->shutdown();
    test.checkNoErrors();
}

void testAllGroups(slag::Backend backend)
{
    for (const layout::Group& group : layout::groups)
    {
        SUBCASE(group.name)
        {
            testGroup(backend, group);
        }
    }
}

} // namespace

#ifdef SLAG_BACKEND_VULKAN
TEST_CASE("Vulkan: buffer data layouts match D3D12's")
{
    testAllGroups(slag::Backend::Vulkan);
}
#endif

#ifdef SLAG_BACKEND_D3D12
TEST_CASE("D3D12: buffer data layouts")
{
    testAllGroups(slag::Backend::D3D12);
}
#endif

#ifdef SLAG_BACKEND_METAL
TEST_CASE("Metal: buffer data layouts match D3D12's")
{
    testAllGroups(slag::Backend::Metal);
}
#endif
