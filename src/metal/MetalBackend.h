#pragma once

// Metal 4 backend (ADR 0074): entry points (one per line in
// BackendFunctions.inl) and the backend's object types. Objective-C++ only.

#include "common/Backend.h"
#include "common/Objects.h"

#import <Metal/Metal.h>

namespace slag {

const BackendInfo* slagBackend_metal();

} // namespace slag

namespace slag::metal {

#define SLAG_BACKEND_FN(ReturnType, name, parameters) ReturnType name parameters;
#include "common/BackendFunctions.inl"
#undef SLAG_BACKEND_FN

struct InstanceImpl : InstanceCommon
{};

// Objective-C members are released by ARC when the object is destroyed.
struct GraphicsDeviceImpl : GraphicsDeviceCommon
{
    id<MTLDevice> device = nil;
};

} // namespace slag::metal
