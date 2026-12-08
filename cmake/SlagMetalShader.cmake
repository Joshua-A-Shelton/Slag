# Writes a .slagmetal file (ADR 0074): a text header, then a metallib.
#
#   SLAGMETAL 1
#   <entry point> <x> <y> <z>     one line per compute entry point
#   <empty line>
#   <metallib bytes>
#
# Metal takes a compute shader's thread group size at dispatch, and Slang's
# Metal output drops [numthreads], so the header carries it from Slang's
# reflection.
#
#   cmake -DREFLECTION=<slangc -reflection-json output> -DMETALLIB=<file> -DOUTPUT=<file>
#         -P SlagMetalShader.cmake

file(READ "${REFLECTION}" reflection)
set(header "SLAGMETAL 1\n")
string(JSON entryCount ERROR_VARIABLE noEntries LENGTH "${reflection}" entryPoints)
if(noEntries)
    set(entryCount 0)
endif()
if(entryCount GREATER 0)
    math(EXPR last "${entryCount} - 1")
    foreach(i RANGE ${last})
        string(JSON stage GET "${reflection}" entryPoints ${i} stage)
        if(stage STREQUAL "compute")
            string(JSON name GET "${reflection}" entryPoints ${i} name)
            string(JSON x GET "${reflection}" entryPoints ${i} threadGroupSize 0)
            string(JSON y GET "${reflection}" entryPoints ${i} threadGroupSize 1)
            string(JSON z GET "${reflection}" entryPoints ${i} threadGroupSize 2)
            string(APPEND header "${name} ${x} ${y} ${z}\n")
        endif()
    endforeach()
endif()
string(APPEND header "\n")
file(WRITE "${OUTPUT}.header" "${header}")
# cmake -E cat copies bytes unchanged.
execute_process(COMMAND "${CMAKE_COMMAND}" -E cat "${OUTPUT}.header" "${METALLIB}"
    OUTPUT_FILE "${OUTPUT}" RESULT_VARIABLE result)
file(REMOVE "${OUTPUT}.header")
if(NOT result EQUAL 0)
    message(FATAL_ERROR "SlagMetalShader: writing ${OUTPUT} failed")
endif()
