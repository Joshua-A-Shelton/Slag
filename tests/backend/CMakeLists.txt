# Backend tests: need a real (or software) GPU, so they carry the "gpu" label.
# Hosted CI excludes them (ctest -LE gpu); the self-hosted GPU runner runs them.

add_executable(slag_backend_tests
    AgilityExports.cpp
    BackendTestMain.cpp
    BufferLayoutTests.cpp
    BufferTests.cpp
    CommandTests.cpp
    ComputeTests.cpp
    CopyTests.cpp
    DefragmentationTests.cpp
    DescriptorTests.cpp
    DeviceLossTests.cpp
    DeviceTests.cpp
    InstanceTests.cpp
    MemoryTests.cpp
    NativeTests.cpp
    QueryTests.cpp
    ImageCheck.cpp
    RenderTests.cpp
    SceneTests.cpp
    TextureTests.cpp
    UtilTests.cpp)
target_link_libraries(slag_backend_tests PRIVATE slag::slag doctest::doctest)
# DeviceLossTests.cpp uses internals: a lost device can't be had otherwise.
target_include_directories(slag_backend_tests PRIVATE "${PROJECT_SOURCE_DIR}/src")
if(SLAG_BACKEND_METAL)
    # slag/native/Metal.h and the Metal backend's header are Objective-C++.
    set_source_files_properties(NativeTests.cpp DeviceLossTests.cpp PROPERTIES LANGUAGE OBJCXX COMPILE_OPTIONS "-fobjc-arc")
endif()
if(SLAG_BUILD_RENDERGRAPH)
    find_package(Threads REQUIRED)
    target_sources(slag_backend_tests PRIVATE RenderGraphTests.cpp)
    target_link_libraries(slag_backend_tests PRIVATE slag::rendergraph Threads::Threads)
endif()
doctest_discover_tests(slag_backend_tests PROPERTIES LABELS gpu)

# Shaders for the backend tests (SLAG_SHADER_DIR points at them).
slag_add_shader(slag_backend_tests SOURCE ../shaders/FillBuffer.slang ENTRY computeMain STAGE compute)
slag_add_shader(slag_backend_tests SOURCE ../shaders/DescriptorKinds.slang ENTRY computeMain STAGE compute)
slag_add_shader(slag_backend_tests SOURCE ../shaders/RootConstants.slang ENTRY computeMain STAGE compute)
slag_add_shader(slag_backend_tests SOURCE ../shaders/Matrices.slang ENTRY computeMain STAGE compute)
foreach(group Scalars Vectors Matrices RowMajor Arrays MatrixArrays RowMajorArrays Structs NestedStructs StructArrays
              ArraysInStructs)
    slag_add_shader(slag_backend_tests SOURCE ../shaders/Layout${group}.slang ENTRY computeMain STAGE compute
        ALLOW_LAYOUT_DIFFERENCES)
endforeach()
slag_add_shader(slag_backend_tests SOURCE ../shaders/LayoutPortable.slang ENTRY computeMain STAGE compute)

# The layout check itself (ADR 0034): needs only slangc, so it runs on every
# platform.
add_test(NAME "slag_add_shader reports Metal layout differences"
    COMMAND ${CMAKE_COMMAND}
        -DSLANGC=${SLAG_SLANGC} -DCHECK=${SLAG_LAYOUT_CHECK_SCRIPT}
        -DSHADERS=${PROJECT_SOURCE_DIR}/tests/shaders -DMODULES=${SLAG_SHADER_MODULE_DIR}
        -DOUTPUT=${CMAKE_CURRENT_BINARY_DIR}/layout_check
        -P ${CMAKE_CURRENT_SOURCE_DIR}/LayoutCheckTest.cmake)

# Shaders the toolchain can't build yet (ADR 0034). Each test passes while
# compiling (or validating) fails; once it fails, the case is fixed and the
# shader's path belongs in BufferLayoutTests.cpp.
function(slag_expect_shader_failure name target)
    add_test(NAME "Toolchain still fails: ${name} (${target})"
        COMMAND ${CMAKE_COMMAND}
            -DSLANGC=${SLAG_SLANGC} -DTARGET=${target} -DSPIRV_VAL=${SLAG_SPIRV_VAL}
            -DSOURCE=${PROJECT_SOURCE_DIR}/tests/shaders/${name}.slang
            -DOUTPUT=${CMAKE_CURRENT_BINARY_DIR}/${name}.${target}
            "-DFLAGS=${ARGN}"
            -P ${CMAKE_CURRENT_SOURCE_DIR}/ExpectShaderFailure.cmake)
    set_tests_properties("Toolchain still fails: ${name} (${target})" PROPERTIES WILL_FAIL TRUE)
endfunction()
if(SLAG_BACKEND_VULKAN AND SLAG_SPIRV_VAL)
    foreach(case Arrays MatrixArrays RowMajorArrays Structs NestedStructs StructArrays ArraysInStructs RowMajorPacking)
        slag_expect_shader_failure(LayoutKnownFailure${case} spirv ${SLAG_SLANG_SPIRV_FLAGS})
    endforeach()
endif()
if(SLAG_BACKEND_D3D12)
    slag_expect_shader_failure(LayoutKnownFailureDxcArrays dxil)
endif()
slag_add_shader(slag_backend_tests SOURCE ../shaders/ReadPoison.slang ENTRY computeMain STAGE compute)
slag_add_shader(slag_backend_tests SOURCE ../shaders/Triangle.slang ENTRY vertexMain STAGE vertex)
slag_add_shader(slag_backend_tests SOURCE ../shaders/Triangle.slang ENTRY pixelMain STAGE pixel)
slag_add_shader(slag_backend_tests SOURCE ../shaders/DrawId.slang ENTRY vertexMain STAGE vertex)
slag_add_shader(slag_backend_tests SOURCE ../shaders/DrawId.slang ENTRY pixelMain STAGE pixel)
slag_add_shader(slag_backend_tests SOURCE ../shaders/FullScreen.slang ENTRY vertexMain STAGE vertex)
slag_add_shader(slag_backend_tests SOURCE ../shaders/Discard.slang ENTRY pixelMain STAGE pixel)
slag_add_shader(slag_backend_tests SOURCE ../shaders/DepthRead.slang ENTRY pixelMain STAGE pixel)
slag_add_shader(slag_backend_tests SOURCE ../shaders/Scene.slang ENTRY vertexMain STAGE vertex)
slag_add_shader(slag_backend_tests SOURCE ../shaders/Scene.slang ENTRY pixelMain STAGE pixel)
if(SLAG_PORTABLE_TESTS)
    set(_golden_dir golden)
else()
    set(_golden_dir "${PROJECT_SOURCE_DIR}/tests/golden")
endif()
target_compile_definitions(slag_backend_tests PRIVATE "SLAG_GOLDEN_DIR=\"${_golden_dir}\"")
if(SLAG_BACKEND_D3D12)
    target_compile_definitions(slag_backend_tests PRIVATE SLAG_TEST_AGILITY_SDK_VERSION=${SLAG_AGILITY_SDK_VERSION})
endif()
slag_copy_agility_runtime(slag_backend_tests)
