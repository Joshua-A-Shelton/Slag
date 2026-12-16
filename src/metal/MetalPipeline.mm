// Pipelines (ADRs 0036-0042, 0074), built by the device's MTL4Compiler from
// .slagmetal shaders: a header with compute thread group sizes, then a
// metallib (cmake/SlagMetalShader.cmake).

#include "common/Logging.h"
#include "metal/MetalBackend.h"

#include <cstdlib>
#include <cstring>

namespace slag::metal {

namespace {

constexpr char magicLine[] = "SLAGMETAL 1\n";

struct MetalShader
{
    const uint8_t* metallib = nullptr;
    size_t size = 0;
    MTLSize threadsPerThreadgroup = {}; // zero unless the header lists the entry point
};

// Reads one header line ("name x y z") and moves past it; false at the
// blank line that ends the header, or on malformed input.
bool readLine(const char*& cursor, const char* end, const char* entryPoint, MetalShader& shader, bool& ok)
{
    const char* newline = static_cast<const char*>(std::memchr(cursor, '\n', static_cast<size_t>(end - cursor)));
    if (!newline)
    {
        ok = false;
        return false;
    }
    if (newline == cursor)
    {
        cursor = newline + 1;
        return false; // the blank line
    }
    const char* space = static_cast<const char*>(std::memchr(cursor, ' ', static_cast<size_t>(newline - cursor)));
    if (!space)
    {
        ok = false;
        return false;
    }
    size_t nameLength = static_cast<size_t>(space - cursor);
    if (std::strlen(entryPoint) == nameLength && std::memcmp(cursor, entryPoint, nameLength) == 0)
    {
        // The line is "x y z" from here; strtoul stops at spaces and the newline.
        char* next = nullptr;
        unsigned long x = std::strtoul(space + 1, &next, 10);
        unsigned long y = std::strtoul(next, &next, 10);
        unsigned long z = std::strtoul(next, &next, 10);
        shader.threadsPerThreadgroup = MTLSizeMake(x, y, z);
    }
    cursor = newline + 1;
    return true;
}

// The first .slagmetal binary of a stage, split into header values and the
// metallib.
bool findShader(const ShaderStage& stage, MetalShader& shader)
{
    for (const ShaderBinary& binary : stage.binaries)
    {
        if (binary.format != ShaderFormat::Metallib || !binary.data)
        {
            continue;
        }
        const char* begin = static_cast<const char*>(binary.data);
        const char* end = begin + binary.size;
        size_t magicLength = sizeof(magicLine) - 1;
        if (binary.size < magicLength || std::memcmp(begin, magicLine, magicLength) != 0)
        {
            return false;
        }
        const char* cursor = begin + magicLength;
        bool ok = true;
        while (readLine(cursor, end, stage.entryPoint, shader, ok))
        {
        }
        if (!ok)
        {
            return false;
        }
        shader.metallib = reinterpret_cast<const uint8_t*>(cursor);
        shader.size = static_cast<size_t>(end - cursor);
        return shader.size > 0;
    }
    return false;
}

void reportError(GraphicsDeviceImpl& device, const char* function, const char* what, const char* name, NSError* error)
{
    logMessage(messageSink(device.instance), MessageSeverity::Error, MessageSource::Slag,
               "slag: GraphicsDevice::%s: %s (pipeline \"%s\")%s%s", function, what, name ? name : "",
               error ? ": " : "", error ? error.localizedDescription.UTF8String : "");
}

// A function descriptor for the stage's entry point, or nil.
MTL4LibraryFunctionDescriptor* functionDescriptor(GraphicsDeviceImpl& device, const MetalShader& shader,
                                                  const char* entryPoint, NSError** error)
{
    dispatch_data_t data =
        dispatch_data_create(shader.metallib, shader.size, nullptr, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    id<MTLLibrary> library = [device.device newLibraryWithData:data error:error];
    if (!library)
    {
        return nil;
    }
    MTL4LibraryFunctionDescriptor* function = [MTL4LibraryFunctionDescriptor new];
    function.name = [NSString stringWithUTF8String:entryPoint];
    function.library = library;
    return function;
}

NSString* label(const char* debugName)
{
    return debugName && *debugName ? [NSString stringWithUTF8String:debugName] : nil;
}

MTLBlendFactor toBlendFactor(BlendFactor factor)
{
    switch (factor)
    {
    case BlendFactor::Zero:
        return MTLBlendFactorZero;
    case BlendFactor::One:
        return MTLBlendFactorOne;
    case BlendFactor::SrcColor:
        return MTLBlendFactorSourceColor;
    case BlendFactor::InvSrcColor:
        return MTLBlendFactorOneMinusSourceColor;
    case BlendFactor::SrcAlpha:
        return MTLBlendFactorSourceAlpha;
    case BlendFactor::InvSrcAlpha:
        return MTLBlendFactorOneMinusSourceAlpha;
    case BlendFactor::SrcAlphaSaturate:
        return MTLBlendFactorSourceAlphaSaturated;
    case BlendFactor::DestColor:
        return MTLBlendFactorDestinationColor;
    case BlendFactor::InvDestColor:
        return MTLBlendFactorOneMinusDestinationColor;
    case BlendFactor::DestAlpha:
        return MTLBlendFactorDestinationAlpha;
    case BlendFactor::InvDestAlpha:
        return MTLBlendFactorOneMinusDestinationAlpha;
    case BlendFactor::BlendConstant:
        return MTLBlendFactorBlendColor;
    case BlendFactor::InvBlendConstant:
        return MTLBlendFactorOneMinusBlendColor;
    case BlendFactor::Src1Color:
        return MTLBlendFactorSource1Color;
    case BlendFactor::InvSrc1Color:
        return MTLBlendFactorOneMinusSource1Color;
    case BlendFactor::Src1Alpha:
        return MTLBlendFactorSource1Alpha;
    case BlendFactor::InvSrc1Alpha:
        return MTLBlendFactorOneMinusSource1Alpha;
    }
    return MTLBlendFactorZero;
}

MTLBlendOperation toBlendOperation(BlendOp op)
{
    switch (op)
    {
    case BlendOp::Add:
        return MTLBlendOperationAdd;
    case BlendOp::Subtract:
        return MTLBlendOperationSubtract;
    case BlendOp::ReverseSubtract:
        return MTLBlendOperationReverseSubtract;
    case BlendOp::Min:
        return MTLBlendOperationMin;
    case BlendOp::Max:
        return MTLBlendOperationMax;
    }
    return MTLBlendOperationAdd;
}

// Metal's write mask bits run the other way (red is the highest).
MTLColorWriteMask toWriteMask(ColorWriteMask mask)
{
    MTLColorWriteMask result = MTLColorWriteMaskNone;
    result |= (mask & ColorWriteMask::Red) != ColorWriteMask::None ? MTLColorWriteMaskRed : 0;
    result |= (mask & ColorWriteMask::Green) != ColorWriteMask::None ? MTLColorWriteMaskGreen : 0;
    result |= (mask & ColorWriteMask::Blue) != ColorWriteMask::None ? MTLColorWriteMaskBlue : 0;
    result |= (mask & ColorWriteMask::Alpha) != ColorWriteMask::None ? MTLColorWriteMaskAlpha : 0;
    return result;
}

MTLStencilOperation toStencilOperation(StencilOp op)
{
    switch (op)
    {
    case StencilOp::Keep:
        return MTLStencilOperationKeep;
    case StencilOp::Zero:
        return MTLStencilOperationZero;
    case StencilOp::Replace:
        return MTLStencilOperationReplace;
    case StencilOp::IncrementSaturate:
        return MTLStencilOperationIncrementClamp;
    case StencilOp::DecrementSaturate:
        return MTLStencilOperationDecrementClamp;
    case StencilOp::Invert:
        return MTLStencilOperationInvert;
    case StencilOp::IncrementWrap:
        return MTLStencilOperationIncrementWrap;
    case StencilOp::DecrementWrap:
        return MTLStencilOperationDecrementWrap;
    }
    return MTLStencilOperationKeep;
}

MTLStencilDescriptor* toStencil(const StencilFaceState& face, const DepthStencilState& state)
{
    MTLStencilDescriptor* stencil = [MTLStencilDescriptor new];
    stencil.stencilFailureOperation = toStencilOperation(face.failOp);
    stencil.depthFailureOperation = toStencilOperation(face.depthFailOp);
    stencil.depthStencilPassOperation = toStencilOperation(face.passOp);
    stencil.stencilCompareFunction = toMTLCompareFunction(face.compareOp);
    stencil.readMask = state.stencilReadMask;
    stencil.writeMask = state.stencilWriteMask;
    return stencil;
}

void setTopology(const GraphicsPipelineDesc& desc, MTL4RenderPipelineDescriptor* pipelineDesc, PipelineImpl& pipeline)
{
    switch (desc.topology)
    {
    case PrimitiveTopology::PointList:
        pipeline.primitiveType = MTLPrimitiveTypePoint;
        pipelineDesc.inputPrimitiveTopology = MTLPrimitiveTopologyClassPoint;
        break;
    case PrimitiveTopology::LineList:
    case PrimitiveTopology::LineStrip:
        pipeline.primitiveType =
            desc.topology == PrimitiveTopology::LineList ? MTLPrimitiveTypeLine : MTLPrimitiveTypeLineStrip;
        pipelineDesc.inputPrimitiveTopology = MTLPrimitiveTopologyClassLine;
        break;
    case PrimitiveTopology::TriangleList:
    case PrimitiveTopology::TriangleStrip:
        pipeline.primitiveType =
            desc.topology == PrimitiveTopology::TriangleList ? MTLPrimitiveTypeTriangle : MTLPrimitiveTypeTriangleStrip;
        pipelineDesc.inputPrimitiveTopology = MTLPrimitiveTopologyClassTriangle;
        break;
    }
}

// Strides come with the vertex buffers (ADR 0038): Metal's dynamic strides.
MTLVertexDescriptor* vertexDescriptor(const VertexInputLayout& input)
{
    MTLVertexDescriptor* vertex = [MTLVertexDescriptor vertexDescriptor];
    for (const VertexAttribute& attribute : input.attributes)
    {
        MTLVertexAttributeDescriptor* target = vertex.attributes[attribute.location];
        target.format = toMTLVertexFormat(attribute.format);
        target.offset = attribute.offset;
        target.bufferIndex = vertexBufferBase + attribute.slot;
    }
    for (size_t slot = 0; slot < input.slots.size(); ++slot)
    {
        MTLVertexBufferLayoutDescriptor* layout = vertex.layouts[vertexBufferBase + slot];
        layout.stride = MTLBufferLayoutStrideDynamic;
        layout.stepFunction = input.slots[slot] == VertexStepRate::PerInstance ? MTLVertexStepFunctionPerInstance
                                                                               : MTLVertexStepFunctionPerVertex;
        layout.stepRate = 1;
    }
    return vertex;
}

void setRasterizer(const RasterizerState& rasterizer, PipelineImpl& pipeline)
{
    pipeline.cullMode = rasterizer.cullMode == CullMode::Front  ? MTLCullModeFront
                        : rasterizer.cullMode == CullMode::Back ? MTLCullModeBack
                                                                : MTLCullModeNone;
    // Metal and D3D12 both flip y between clip space and the framebuffer, so
    // winding means the same on both.
    pipeline.frontFace = rasterizer.frontCounterClockwise ? MTLWindingCounterClockwise : MTLWindingClockwise;
    pipeline.fillMode = rasterizer.fillMode == FillMode::Wireframe ? MTLTriangleFillModeLines : MTLTriangleFillModeFill;
    pipeline.depthClipMode = rasterizer.depthClip ? MTLDepthClipModeClip : MTLDepthClipModeClamp;
    pipeline.depthBias = rasterizer.depthBias;
    pipeline.depthBiasSlopeScale = rasterizer.depthBiasSlopeScale;
    pipeline.depthBiasClamp = rasterizer.depthBiasClamp;
}

} // namespace

MTLCompareFunction toMTLCompareFunction(CompareOp op)
{
    switch (op)
    {
    case CompareOp::Never:
        return MTLCompareFunctionNever;
    case CompareOp::Less:
        return MTLCompareFunctionLess;
    case CompareOp::Equal:
        return MTLCompareFunctionEqual;
    case CompareOp::LessEqual:
        return MTLCompareFunctionLessEqual;
    case CompareOp::Greater:
        return MTLCompareFunctionGreater;
    case CompareOp::NotEqual:
        return MTLCompareFunctionNotEqual;
    case CompareOp::GreaterEqual:
        return MTLCompareFunctionGreaterEqual;
    case CompareOp::Always:
        return MTLCompareFunctionAlways;
    }
    return MTLCompareFunctionAlways;
}

Result<PipelineCommon*> createComputePipeline(GraphicsDeviceCommon* common, const ComputePipelineDesc& desc)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    MetalShader shader;
    if (!findShader(desc.compute, shader) || shader.threadsPerThreadgroup.width == 0)
    {
        reportError(device, "createComputePipeline",
                    "no .slagmetal binary listing the entry point's thread group size was offered", desc.debugName,
                    nil);
        return Status::Unsupported;
    }
    auto* pipeline = device.instance->allocator.create<PipelineImpl>();
    if (!pipeline)
    {
        return Status::OutOfHostMemory;
    }
    pipeline->device = &device;
    pipeline->functions = device.functions;
    pipeline->kind = PipelineKind::Compute;
    pipeline->threadsPerThreadgroup = shader.threadsPerThreadgroup;
    @autoreleasepool
    {
        NSError* error = nil;
        MTL4ComputePipelineDescriptor* pipelineDesc = [MTL4ComputePipelineDescriptor new];
        pipelineDesc.label = label(desc.debugName);
        pipelineDesc.computeFunctionDescriptor = functionDescriptor(device, shader, desc.compute.entryPoint, &error);
        if (pipelineDesc.computeFunctionDescriptor)
        {
            pipeline->compute = [device.compiler newComputePipelineStateWithDescriptor:pipelineDesc
                                                                   compilerTaskOptions:nil
                                                                                 error:&error];
        }
        if (!pipeline->compute)
        {
            reportError(device, "createComputePipeline", "Metal couldn't build the pipeline", desc.debugName, error);
            device.instance->allocator.destroy(pipeline);
            return Status::Unsupported;
        }
    }
    return static_cast<PipelineCommon*>(pipeline);
}

Result<PipelineCommon*> createGraphicsPipeline(GraphicsDeviceCommon* common, const GraphicsPipelineDesc& desc)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    MetalShader vertexShader;
    MetalShader pixelShader;
    bool hasPixel = !desc.pixel.binaries.empty();
    if (!findShader(desc.vertex, vertexShader) || (hasPixel && !findShader(desc.pixel, pixelShader)))
    {
        reportError(device, "createGraphicsPipeline", "no valid .slagmetal binary was offered", desc.debugName, nil);
        return Status::Unsupported;
    }
    auto* pipeline = device.instance->allocator.create<PipelineImpl>();
    if (!pipeline)
    {
        return Status::OutOfHostMemory;
    }
    pipeline->device = &device;
    pipeline->functions = device.functions;
    pipeline->kind = PipelineKind::Graphics;
    @autoreleasepool
    {
        NSError* error = nil;
        MTL4RenderPipelineDescriptor* pipelineDesc = [MTL4RenderPipelineDescriptor new];
        pipelineDesc.label = label(desc.debugName);
        pipelineDesc.vertexFunctionDescriptor =
            functionDescriptor(device, vertexShader, desc.vertex.entryPoint, &error);
        if (hasPixel && pipelineDesc.vertexFunctionDescriptor)
        {
            pipelineDesc.fragmentFunctionDescriptor =
                functionDescriptor(device, pixelShader, desc.pixel.entryPoint, &error);
        }
        if (!pipelineDesc.vertexFunctionDescriptor || (hasPixel && !pipelineDesc.fragmentFunctionDescriptor))
        {
            reportError(device, "createGraphicsPipeline", "Metal couldn't load a shader", desc.debugName, error);
            device.instance->allocator.destroy(pipeline);
            return Status::Unsupported;
        }
        if (!desc.vertexInput.attributes.empty())
        {
            pipelineDesc.vertexDescriptor = vertexDescriptor(desc.vertexInput);
        }
        setTopology(desc, pipelineDesc, *pipeline);
        pipelineDesc.rasterSampleCount = desc.sampleCount;
        pipelineDesc.alphaToCoverageState =
            desc.blend.alphaToCoverage ? MTL4AlphaToCoverageStateEnabled : MTL4AlphaToCoverageStateDisabled;
        for (size_t i = 0; i < desc.colorFormats.size(); ++i)
        {
            const ColorTargetBlend& blend = desc.blend.targets[i];
            MTL4RenderPipelineColorAttachmentDescriptor* target = pipelineDesc.colorAttachments[i];
            target.pixelFormat = toMTLPixelFormat(desc.colorFormats[i]);
            target.blendingState = blend.blendEnable ? MTL4BlendStateEnabled : MTL4BlendStateDisabled;
            target.sourceRGBBlendFactor = toBlendFactor(blend.srcColorFactor);
            target.destinationRGBBlendFactor = toBlendFactor(blend.destColorFactor);
            target.rgbBlendOperation = toBlendOperation(blend.colorOp);
            target.sourceAlphaBlendFactor = toBlendFactor(blend.srcAlphaFactor);
            target.destinationAlphaBlendFactor = toBlendFactor(blend.destAlphaFactor);
            target.alphaBlendOperation = toBlendOperation(blend.alphaOp);
            target.writeMask = toWriteMask(blend.writeMask);
        }
        pipeline->render = [device.compiler newRenderPipelineStateWithDescriptor:pipelineDesc
                                                             compilerTaskOptions:nil
                                                                           error:&error];
        if (!pipeline->render)
        {
            reportError(device, "createGraphicsPipeline", "Metal couldn't build the pipeline", desc.debugName, error);
            device.instance->allocator.destroy(pipeline);
            return Status::Unsupported;
        }

        // D3D12 writes no depth without the depth test; neither does this.
        const DepthStencilState& state = desc.depthStencil;
        MTLDepthStencilDescriptor* depthStencilDesc = [MTLDepthStencilDescriptor new];
        depthStencilDesc.depthCompareFunction =
            state.depthTest ? toMTLCompareFunction(state.depthCompareOp) : MTLCompareFunctionAlways;
        depthStencilDesc.depthWriteEnabled = state.depthTest && state.depthWrite;
        if (state.stencilTest)
        {
            depthStencilDesc.frontFaceStencil = toStencil(state.front, state);
            depthStencilDesc.backFaceStencil = toStencil(state.back, state);
        }
        if (NSString* name = label(desc.debugName))
        {
            depthStencilDesc.label = name; // a nil label is an assertion failure here, unlike on pipelines
        }
        pipeline->depthStencil = [device.device newDepthStencilStateWithDescriptor:depthStencilDesc];
        pipeline->depthBoundsTest = state.depthBoundsTest;
        if (!pipeline->depthStencil)
        {
            device.instance->allocator.destroy(pipeline);
            return Status::OutOfDeviceMemory;
        }
    }
    setRasterizer(desc.rasterizer, *pipeline);
    return static_cast<PipelineCommon*>(pipeline);
}

// Metal 4's MTL4Archive could hold pipelines between runs; not used yet.
// Nothing to save: the system shader cache stands in (ADR 0074).
size_t pipelineCacheData(const GraphicsDeviceCommon*, std::span<std::byte>)
{
    return 0;
}

void destroyPipeline(GraphicsDeviceCommon* common, PipelineCommon* object)
{
    auto& device = *static_cast<GraphicsDeviceImpl*>(common);
    auto* pipeline = static_cast<PipelineImpl*>(object);
    pipeline->compute = nil;
    pipeline->render = nil;
    pipeline->depthStencil = nil;
    destroyObject(device.instance, pipeline);
}

} // namespace slag::metal
