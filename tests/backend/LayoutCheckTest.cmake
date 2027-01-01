# Runs cmake/SlagLayoutCheck.cmake on a shader that breaks the layout rule
# and on one that follows it (ADR 0034).
#
#   cmake -DSLANGC=... -DCHECK=<SlagLayoutCheck.cmake> -DSHADERS=<tests/shaders> -DMODULES=<shaders>
#         -DOUTPUT=<folder> -P LayoutCheckTest.cmake

file(MAKE_DIRECTORY "${OUTPUT}")

function(check result errors name entry stage)
    foreach(target metal hlsl)
        execute_process(
            COMMAND "${SLANGC}" "${SHADERS}/${name}.slang" -target ${target} -stage ${stage} -entry ${entry}
                    -I "${MODULES}" -warnings-disable 39029 -reflection-json "${OUTPUT}/${name}.${target}.json"
                    -o "${OUTPUT}/${name}.${target}"
            COMMAND_ERROR_IS_FATAL ANY)
    endforeach()
    execute_process(
        COMMAND "${CMAKE_COMMAND}" "-DMETAL=${OUTPUT}/${name}.metal.json" "-DHLSL=${OUTPUT}/${name}.hlsl.json"
                -DSHADER=${name}.slang -DENTRY=${entry} -P "${CHECK}"
        RESULT_VARIABLE code ERROR_VARIABLE text)
    set(${result} "${code}" PARENT_SCOPE)
    set(${errors} "${text}" PARENT_SCOPE)
endfunction()

check(result errors Lighting pixelMain pixel)
if(result EQUAL 0)
    message(FATAL_ERROR "Lighting.slang passed the check")
endif()
set(prefix "slag_add_shader: Lighting.slang (pixelMain): g_root")
foreach(expected
        "${prefix}.radius is at byte 32 on Metal but byte 28 on D3D12 and Vulkan (ADR 0034)"
        "${prefix}.weights has 4 bytes between elements on Metal but 16 on D3D12 and Vulkan (ADR 0034)"
        "${prefix}.rotation takes 16 bytes on Metal but 32 on D3D12 and Vulkan (ADR 0034)"
        "${prefix}.enabled is a bool, which takes 1 byte on Metal but 4 on D3D12 and Vulkan; use uint (ADR 0034)")
    string(FIND "${errors}" "${expected}" at)
    if(at EQUAL -1)
        message(FATAL_ERROR "missing: ${expected}\nin:\n${errors}")
    endif()
endforeach()

check(result errors LayoutPortable computeMain compute)
if(NOT result EQUAL 0)
    message(FATAL_ERROR "LayoutPortable.slang failed the check:\n${errors}")
endif()
