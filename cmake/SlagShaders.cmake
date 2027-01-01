# Compiles Slang shaders for tests, samples, and tools (ADR 0034). The library
# itself never compiles shaders.
#
#   slag_add_shader(<target> SOURCE <file.slang> ENTRY <name> STAGE <compute|vertex|pixel>
#                   [ALLOW_LAYOUT_DIFFERENCES])
#
# Writes <name-of-source>.<entry>.spv (Vulkan backend), .dxil (D3D12 backend)
# and .slagmetal (Metal backend: a metallib behind a header with compute
# thread group sizes, cmake/SlagMetalShader.cmake) into ${CMAKE_CURRENT_BINARY_DIR}/shaders and
# makes <target> depend on them. Shaders can `import slag;`: the slot
# accessors in SLAG_SHADER_MODULE_DIR (ADRs 0073, 0074), which shaders built
# for Metal must use. SPIR-V is checked with spirv-val when it is available and
# SLAG_VALIDATE_SPIRV is on (descriptor-heap SPIR-V needs SPIRV-Tools 2026.3+),
# with scalar block layout, which Slag enables on every device and D3D12's
# layouts need (ADR 0034). With the Metal backend on, a shader whose constant
# buffers or push constants Metal lays out differently from D3D12 and Vulkan
# fails to build (cmake/SlagLayoutCheck.cmake, ADR 0034), unless
# ALLOW_LAYOUT_DIFFERENCES is given.

find_program(SLAG_SLANGC slangc)
find_program(SLAG_SPIRV_VAL spirv-val)
if(SLAG_BACKEND_METAL)
    find_program(SLAG_XCRUN xcrun)
endif()
option(SLAG_VALIDATE_SPIRV "Validate generated SPIR-V with spirv-val" ON)

# Required for every Vulkan shader: descriptor heaps with one shared slot index
# space, D3D register numbers as Vulkan bindings so the root constant buffer
# (register b1) is binding 1, and D3D12's buffer layouts (ADRs 0029, 0034,
# 0044).
# The folder holding slag.slang, for slangc's -I in shader builds of one's own.
set(SLAG_METAL_SHADER_SCRIPT "${CMAKE_CURRENT_LIST_DIR}/SlagMetalShader.cmake")
set(SLAG_LAYOUT_CHECK_SCRIPT "${CMAKE_CURRENT_LIST_DIR}/SlagLayoutCheck.cmake")
get_filename_component(SLAG_SHADER_MODULE_DIR "${CMAKE_CURRENT_LIST_DIR}/../shaders" ABSOLUTE)

set(SLAG_SLANG_SPIRV_FLAGS
    -capability spvDescriptorHeapEXT
    -spirv-unified-descriptor-heap-stride
    -fvk-b-shift 0 0
    -fvk-use-dx-layout
    -fvk-use-entrypoint-name)

# Slang warns about register(b1) having no Vulkan binding on every target;
# for Metal the register alone gives the buffer index (ADR 0074).
set(SLAG_SLANG_METAL_FLAGS -warnings-disable 39029)

function(slag_add_shader target)
    cmake_parse_arguments(ARG "ALLOW_LAYOUT_DIFFERENCES" "SOURCE;ENTRY;STAGE" "" ${ARGN})
    if(NOT ARG_SOURCE OR NOT ARG_ENTRY OR NOT ARG_STAGE)
        message(FATAL_ERROR "slag_add_shader: SOURCE, ENTRY and STAGE are required")
    endif()
    if(NOT SLAG_SLANGC)
        message(FATAL_ERROR "slag_add_shader: slangc not found; set SLAG_SLANGC")
    endif()

    if(ARG_STAGE STREQUAL "compute")
        set(_dxil_profile cs_6_8)
    elseif(ARG_STAGE STREQUAL "vertex")
        set(_dxil_profile vs_6_8)
    elseif(ARG_STAGE STREQUAL "pixel")
        set(_dxil_profile ps_6_8)
    else()
        message(FATAL_ERROR "slag_add_shader: unknown STAGE '${ARG_STAGE}'")
    endif()

    get_filename_component(_source "${ARG_SOURCE}" ABSOLUTE)
    set(_module "${SLAG_SHADER_MODULE_DIR}/slag.slang")
    get_filename_component(_name "${ARG_SOURCE}" NAME_WE)
    set(_out_dir "${CMAKE_CURRENT_BINARY_DIR}/shaders")
    set(_outputs)

    if(SLAG_BACKEND_VULKAN)
        set(_spv "${_out_dir}/${_name}.${ARG_ENTRY}.spv")
        set(_validate)
        if(SLAG_VALIDATE_SPIRV AND SLAG_SPIRV_VAL)
            set(_validate COMMAND "${SLAG_SPIRV_VAL}" --target-env vulkan1.4 --scalar-block-layout "${_spv}")
        endif()
        add_custom_command(OUTPUT "${_spv}"
            COMMAND ${CMAKE_COMMAND} -E make_directory "${_out_dir}"
            COMMAND "${SLAG_SLANGC}" "${_source}" -target spirv -profile spirv_1_6
                -stage ${ARG_STAGE} -entry ${ARG_ENTRY} -I "${SLAG_SHADER_MODULE_DIR}" ${SLAG_SLANG_SPIRV_FLAGS} -o "${_spv}"
            ${_validate}
            DEPENDS "${_source}" "${_module}"
            COMMENT "Slang ${_name}.${ARG_ENTRY} -> SPIR-V"
            VERBATIM)
        list(APPEND _outputs "${_spv}")
    endif()

    if(SLAG_BACKEND_D3D12)
        set(_dxil "${_out_dir}/${_name}.${ARG_ENTRY}.dxil")
        add_custom_command(OUTPUT "${_dxil}"
            COMMAND ${CMAKE_COMMAND} -E make_directory "${_out_dir}"
            COMMAND "${SLAG_SLANGC}" "${_source}" -target dxil -profile ${_dxil_profile}
                -entry ${ARG_ENTRY} -I "${SLAG_SHADER_MODULE_DIR}" -o "${_dxil}"
            DEPENDS "${_source}" "${_module}"
            COMMENT "Slang ${_name}.${ARG_ENTRY} -> DXIL"
            VERBATIM)
        list(APPEND _outputs "${_dxil}")
    endif()

    # Slang writes Metal Shading Language and its reflection; Apple's metal
    # compiler turns the first into a metallib, which SlagMetalShader.cmake
    # wraps with the thread group sizes from the second. Metal reserves
    # `main` (Slang would rename it main_0).
    if(SLAG_BACKEND_METAL)
        if(ARG_ENTRY STREQUAL "main")
            message(FATAL_ERROR "slag_add_shader: Metal can't name an entry point 'main' (${ARG_SOURCE})")
        endif()
        if(NOT SLAG_XCRUN)
            message(FATAL_ERROR "slag_add_shader: xcrun not found; install the Xcode command line tools")
        endif()
        set(_msl "${_out_dir}/${_name}.${ARG_ENTRY}.metal")
        set(_metallib "${_out_dir}/${_name}.${ARG_ENTRY}.metallib")
        set(_reflection "${_out_dir}/${_name}.${ARG_ENTRY}.metal.json")
        set(_slagmetal "${_out_dir}/${_name}.${ARG_ENTRY}.slagmetal")
        set(_layout_check)
        if(NOT ARG_ALLOW_LAYOUT_DIFFERENCES)
            # HLSL reflection has D3D12's layouts, and needs no DXC.
            set(_hlsl "${_out_dir}/${_name}.${ARG_ENTRY}.layout.hlsl")
            get_filename_component(_file "${_source}" NAME)
            set(_layout_check
                COMMAND "${SLAG_SLANGC}" "${_source}" -target hlsl -stage ${ARG_STAGE} -entry ${ARG_ENTRY}
                    -I "${SLAG_SHADER_MODULE_DIR}" -reflection-json "${_hlsl}.json" -o "${_hlsl}"
                COMMAND ${CMAKE_COMMAND} -DMETAL=${_reflection} -DHLSL=${_hlsl}.json -DSHADER=${_file}
                    -DENTRY=${ARG_ENTRY} -P "${SLAG_LAYOUT_CHECK_SCRIPT}")
        endif()
        add_custom_command(OUTPUT "${_slagmetal}"
            COMMAND ${CMAKE_COMMAND} -E make_directory "${_out_dir}"
            COMMAND "${SLAG_SLANGC}" "${_source}" -target metal -stage ${ARG_STAGE} -entry ${ARG_ENTRY}
                -I "${SLAG_SHADER_MODULE_DIR}" ${SLAG_SLANG_METAL_FLAGS} -reflection-json "${_reflection}"
                -o "${_msl}"
            ${_layout_check}
            COMMAND "${SLAG_XCRUN}" -sdk macosx metal -std=metal4.0 -o "${_metallib}" "${_msl}"
            COMMAND ${CMAKE_COMMAND} -DREFLECTION=${_reflection} -DMETALLIB=${_metallib} -DOUTPUT=${_slagmetal}
                -P "${SLAG_METAL_SHADER_SCRIPT}"
            DEPENDS "${_source}" "${_module}" "${SLAG_METAL_SHADER_SCRIPT}" "${SLAG_LAYOUT_CHECK_SCRIPT}"
            COMMENT "Slang ${_name}.${ARG_ENTRY} -> slagmetal"
            VERBATIM)
        list(APPEND _outputs "${_slagmetal}")
    endif()

    set(_shader_target "${target}_shader_${_name}_${ARG_ENTRY}")
    add_custom_target(${_shader_target} DEPENDS ${_outputs})
    add_dependencies(${target} ${_shader_target})
    get_target_property(_type ${target} TYPE)
    if(NOT _type STREQUAL "UTILITY")
        if(SLAG_PORTABLE_TESTS)
            set(_out_dir shaders)
        endif()
        target_compile_definitions(${target} PRIVATE "SLAG_SHADER_DIR=\"${_out_dir}\"")
    endif()
endfunction()
