#include "metal/MetalBackend.h"

namespace slag {

const BackendInfo* slagBackend_metal()
{
    static const BackendFunctions functions = {
#define SLAG_BACKEND_FN(ReturnType, name, parameters) &metal::name,
#include "common/BackendFunctions.inl"
#undef SLAG_BACKEND_FN
    };
    static const BackendInfo info = {Backend::Metal, "Metal", &functions};
    return &info;
}

} // namespace slag
