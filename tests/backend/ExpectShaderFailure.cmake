# Compiles a compute shader with Slag's flags and, for SPIR-V, validates it;
# fails if any step fails. Run by the known-failure tests with WILL_FAIL, so
# they pass while the toolchain can't build the shader, and fail (to be moved
# into the real tests) once it can (ADR 0034).
#
#   cmake -DSLANGC=... -DTARGET=spirv|dxil [-DSPIRV_VAL=...] -DSOURCE=... -DOUTPUT=... "-DFLAGS=..."
#         -P ExpectShaderFailure.cmake

if(TARGET STREQUAL "dxil")
    set(profile cs_6_8)
else()
    set(profile spirv_1_6)
endif()
execute_process(
    COMMAND "${SLANGC}" "${SOURCE}" -target ${TARGET} -profile ${profile} -stage compute -entry main ${FLAGS}
            -o "${OUTPUT}"
    RESULT_VARIABLE compiled)
if(NOT compiled EQUAL 0)
    message(FATAL_ERROR "slangc failed")
endif()
if(TARGET STREQUAL "spirv")
    execute_process(COMMAND "${SPIRV_VAL}" --target-env vulkan1.4 --scalar-block-layout "${OUTPUT}"
        RESULT_VARIABLE valid)
    if(NOT valid EQUAL 0)
        message(FATAL_ERROR "spirv-val failed")
    endif()
endif()
