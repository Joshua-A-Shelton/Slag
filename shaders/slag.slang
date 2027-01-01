// Slag's slot accessors (ADRs 0073, 0074). Shaders read their resources and
// samplers through these instead of indexing ResourceDescriptorHeap /
// SamplerDescriptorHeap, so one source builds for every backend:
//
//   import slag;
//   Texture2D<float4> albedo = heapResource<Texture2D<float4>>(push.albedo);
//   SamplerState linear = heapSampler<SamplerState>(push.linear);
//
// D3D12 and Vulkan output is the same as indexing the heaps directly. On
// Metal each heap is a GPU buffer of 8-byte entries (a texture's or
// sampler's gpuResourceID, a buffer's GPU address) whose two addresses the
// backend binds at buffer(2); push constants are buffer(0) and the root
// constant buffer (register b1) buffer(1).
//
// Metal lays out constant buffers and push constants differently. For structs
// that read the same everywhere, use float4 instead of float3 and uint
// instead of bool, and keep arrays, matrices and nested structs on multiples
// of 16 bytes (the full rule: docs/decisions/0034-shader-access.md).
module slag;

// Metal accepts device pointers only to structs, so each handle is wrapped
// (shader-slang/slang#11970); the planned compiler fix makes this unneeded.
struct SlagHeapEntry<T : IOpaqueDescriptor>
{
    DescriptorHandle<T> handle;
};

struct SlagMetalHeaps
{
    uint64_t resources;
    uint64_t samplers;
};

// Only referenced on Metal, so D3D12 and Vulkan output never contain it.
ConstantBuffer<SlagMetalHeaps> slagMetalHeaps : register(b2);

// The resource in the given slot of the resource heap.
public T heapResource<T : IOpaqueDescriptor>(uint slot)
{
    __target_switch
    {
    case metal: return *((SlagHeapEntry<T>*)slagMetalHeaps.resources)[slot].handle;
    default: return *DescriptorHandle<T>(uint2(slot, 0));
    }
}

// The sampler in the given slot of the sampler heap.
public T heapSampler<T : IOpaqueDescriptor>(uint slot)
{
    __target_switch
    {
    case metal: return *((SlagHeapEntry<T>*)slagMetalHeaps.samplers)[slot].handle;
    default: return *DescriptorHandle<T>(uint2(slot, 0));
    }
}

// Marks a slot that varies across the threads of a wave. Slang has no
// NonUniformResourceIndex for Metal yet (shader-slang/slang#11970), where
// it isn't needed; once it does, shaders call it directly and this goes.
public uint nonUniform(uint slot)
{
    __target_switch
    {
    case metal: return slot;
    default: return NonUniformResourceIndex(slot);
    }
}
