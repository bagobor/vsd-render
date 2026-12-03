cmake_minimum_required(VERSION 3.24)
project(vsd_render LANGUAGES CXX)

# vsd::render, a Vulkan renderer for meshes with materials (docs/library.md).
# The examples and the tests are built on top of it. Pulled into another
# project with add_subdirectory() or FetchContent, only the library is built
# unless these are switched on.
option(VSD_BUILD_EXAMPLES "Build the examples that use vsd::render" ${PROJECT_IS_TOP_LEVEL})
option(VSD_BUILD_TESTS    "Build the CPU checks run by ctest" ${PROJECT_IS_TOP_LEVEL})
# A host program that already compiles cgltf's and stb_image's implementations
# (CGLTF_IMPLEMENTATION, STB_IMAGE_IMPLEMENTATION) turns this off, so the two
# copies do not collide at link time; the library then uses the host's.
option(VSD_THIRD_PARTY_IMPLEMENTATIONS "Compile cgltf's and stb_image's implementations into vsd::render" ON)
# The examples and tests link nothing else that provides cgltf and stb_image.
if(NOT VSD_THIRD_PARTY_IMPLEMENTATIONS AND (VSD_BUILD_EXAMPLES OR VSD_BUILD_TESTS))
    message(FATAL_ERROR "VSD_THIRD_PARTY_IMPLEMENTATIONS=OFF needs VSD_BUILD_EXAMPLES and "
                        "VSD_BUILD_TESTS off: they have no cgltf or stb_image implementation")
endif()

set(CMAKE_CXX_STANDARD 23)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type" FORCE)
endif()

# ---------------------------------------------------------------- dependencies
find_package(Vulkan REQUIRED)

include(FetchContent)

if(VSD_BUILD_EXAMPLES AND NOT TARGET glfw)
find_package(glfw3 3.3 QUIET)
endif()
if(VSD_BUILD_EXAMPLES AND NOT glfw3_FOUND AND NOT TARGET glfw)
    message(STATUS "glfw3 not found locally - fetching it")
    set(GLFW_BUILD_DOCS OFF CACHE BOOL "" FORCE)
    set(GLFW_BUILD_TESTS OFF CACHE BOOL "" FORCE)
    set(GLFW_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
    FetchContent_Declare(glfw
        GIT_REPOSITORY https://github.com/glfw/glfw.git
        GIT_TAG 3.4
        GIT_SHALLOW TRUE)
    FetchContent_MakeAvailable(glfw)
endif()

# The library draws no UI of its own. A parent that wants Dear ImGui fetched
# with the same pin (for vsd/imgui_properties.hpp) sets VSD_FETCH_IMGUI ON.
if(NOT DEFINED VSD_FETCH_IMGUI)
    set(VSD_FETCH_IMGUI OFF)
endif()
include(${CMAKE_CURRENT_SOURCE_DIR}/cmake/Dependencies.cmake)

# The Khronos sample model the variant and shadow-twin tests load. Off by
# default, because it is third-party CC-BY data; without it those two tests
# report SKIPPED. Downloaded into assets/models/gltf/ (gitignored).
if(PROJECT_IS_TOP_LEVEL)
option(VSD_SAMPLE_MODELS
       "Download the Khronos sample models the 'textured' and 'variants' scenes place"
       OFF)
if(VSD_SAMPLE_MODELS)
    # Pinned to a commit rather than to main. An asset repository publishes no
    # releases, and a hash pinned to a moving branch verifies nothing: it would
    # start failing the day upstream re-exports a model, which is precisely the
    # day the bytes should be looked at rather than trusted.
    set(VSD_SAMPLE_MODEL_COMMIT 90d7ede14c7e280af263824604b427a1ca02cb66)
    set(VSD_SAMPLE_MODEL_DIR "${CMAKE_CURRENT_SOURCE_DIR}/assets/models/gltf")

    function(vsd_fetch_sample_model name sha256)
        # file(DOWNLOAD) with EXPECTED_HASH hashes what is already there and
        # skips the transfer when it matches, so this is a no-op on rebuilds.
        file(DOWNLOAD
            "https://raw.githubusercontent.com/KhronosGroup/glTF-Sample-Assets/${VSD_SAMPLE_MODEL_COMMIT}/Models/${name}/glTF-Binary/${name}.glb"
            "${VSD_SAMPLE_MODEL_DIR}/${name}.glb"
            EXPECTED_HASH "SHA256=${sha256}"
            TLS_VERIFY ON
            SHOW_PROGRESS)
    endfunction()

    vsd_fetch_sample_model(ChronographWatch
        8e875fcd83efb433afed9ef1c18b2c2b2e075e2bf48371cadfd2a3cf529f1aef)
endif()
endif()

# ------------------------------------------------------------- shader cooking
# Every pass is written in Slang (https://github.com/shader-slang/slang) in
# shaders/vsd.slang, with slang-effects attributes saying which passes each
# entry point belongs to and what fixed-function state they draw with. sfxc
# cooks it into a package: SPIR-V, descriptor bindings, vertex inputs and
# state, which the renderer builds its pipelines from.
include(${CMAKE_CURRENT_SOURCE_DIR}/cmake/SlangEffects.cmake)

set(SHADER_OUT_DIR "${CMAKE_CURRENT_BINARY_DIR}/shaders")
file(MAKE_DIRECTORY "${SHADER_OUT_DIR}")

# Cooks shaders/<SRC_NAME> into <OUT_NAME>.sfxpkg. Extra arguments go to sfxc,
# which is how the no-multiview variant is produced. Matrices are column-major,
# as glm writes them.
macro(add_effect OUT_NAME SRC_NAME)
    set(_pkg "${SHADER_OUT_DIR}/${OUT_NAME}.sfxpkg")
    set(_src "${CMAKE_CURRENT_SOURCE_DIR}/shaders/${SRC_NAME}")
    add_custom_command(
        OUTPUT ${_pkg}
        COMMAND sfxc -O2 -matrix-layout-column-major --target spirv ${ARGN} "${_src}" -o "${_pkg}" --depfile "${_pkg}.d"
        DEPENDS sfxc "${_src}"
        DEPFILE "${_pkg}.d"
        COMMENT "sfxc ${SRC_NAME} -> ${OUT_NAME}.sfxpkg"
        VERBATIM)
    list(APPEND SHADER_PACKAGES ${_pkg})
endmacro()

# Every pass lives in one .slang file.
set(SHADER_PACKAGES "")
add_effect(vsd vsd.slang)
# Same source without the SV_ViewID entry points, for devices lacking multiview.
add_effect(vsd_single vsd.slang -DVSD_NO_MULTIVIEW)

add_custom_target(vsd_shaders DEPENDS ${SHADER_PACKAGES})

# Same warnings everywhere this project compiles its own code.
function(vsd_warnings target)
    if(MSVC)
        target_compile_options(${target} PRIVATE /W4)
    else()
        # Vulkan structs are brace-initialised with just sType; the rest is zeroed.
        target_compile_options(${target} PRIVATE
            -Wall -Wextra -Wno-unused-parameter -Wno-missing-field-initializers)
    endif()
endfunction()

# --------------------------------------------------------------------- library
# Everything that turns a SceneData into pixels: device, swapchain, scene
# building, glTF and in-code meshes, the renderer. No window system and no UI -
# the caller supplies the surface (Device's SurfaceFactory) and may draw over
# the result (Renderer::setOverlay).
add_library(vsd_render STATIC
    src/vsd/device.cpp
    src/vsd/swapchain.cpp
    src/vsd/scene.cpp
    src/vsd/scene_file.cpp
    src/vsd/gltf_loader.cpp
    src/vsd/gltf_animation.cpp
    src/vsd/texture_loader.cpp
    src/vsd/model_builder.cpp
    src/vsd/camera.cpp
    src/vsd/picking.cpp
    src/vsd/properties.cpp
    src/vsd/culling.cpp
    src/vsd/renderer.cpp)
add_library(vsd::render ALIAS vsd_render)
add_dependencies(vsd_render vsd_shaders)

# Headers are included as <vsd/renderer.hpp> and friends.
target_include_directories(vsd_render PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/src")
# The headers need C++20; the library itself is built as C++23.
target_compile_features(vsd_render PUBLIC cxx_std_20)
set_target_properties(vsd_render PROPERTIES CXX_STANDARD 23 CXX_STANDARD_REQUIRED ON)
target_link_libraries(vsd_render
    PUBLIC  Vulkan::Vulkan glm::glm props::props
    PRIVATE nlohmann_json::nlohmann_json cgltf stb_image meshoptimizer sfx::vk)
# The build-tree shader directory is the fallback when Config::shaderDir and
# $VSD_SHADER_DIR are both empty, which is what makes a plain add_subdirectory
# work with no setup.
target_compile_definitions(vsd_render PRIVATE
    SHADER_BUILD_DIR="${SHADER_OUT_DIR}")
if(NOT VSD_THIRD_PARTY_IMPLEMENTATIONS)
    target_compile_definitions(vsd_render PRIVATE VSD_NO_THIRD_PARTY_IMPLEMENTATIONS)
endif()
# A program with JSON scenes can name its asset folder here; loadSceneFile()
# then also looks in <VSD_ASSET_DIR>/scenes, wherever the program runs from.
set(VSD_ASSET_DIR "" CACHE PATH "Asset folder scene files are also looked up in (optional)")
if(VSD_ASSET_DIR)
    target_compile_definitions(vsd_render PRIVATE ASSET_SOURCE_DIR="${VSD_ASSET_DIR}")
endif()
vsd_warnings(vsd_render)

# Where the cooked shader packages land, for a parent project that ships them.
set(VSD_SHADER_DIR "${SHADER_OUT_DIR}" CACHE INTERNAL "vsd::render's compiled shaders")

# Copies the cooked shader packages into a `shaders` directory next to `target`'s
# binary after every build, for a program that has to run away from this build
# tree. Point Config::shaderDir at it (or rely on the ./shaders fallback when
# the program runs from its own directory).
function(vsd_copy_shaders target)
    add_dependencies(${target} vsd_shaders)
    add_custom_command(TARGET ${target} POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E copy_directory "${VSD_SHADER_DIR}"
                "$<TARGET_FILE_DIR:${target}>/shaders"
        COMMENT "Copying vsd::render shaders next to ${target}"
        VERBATIM)
endfunction()

# -------------------------------------------------------------------- examples
if(VSD_BUILD_EXAMPLES)
    add_subdirectory(examples/mesh_viewer)
    add_subdirectory(examples/offscreen)
endif()

# ----------------------------------------------------------------------- tests
if(VSD_BUILD_TESTS)
# CPU checks of the depth-of-field lens model against the real camera.
enable_testing()
add_executable(dof_lens_check tests/dof_lens_check.cpp)
target_link_libraries(dof_lens_check PRIVATE vsd::render)
vsd_warnings(dof_lens_check)
add_test(NAME dof_lens COMMAND dof_lens_check)

# CPU checks of the --camera / --look-at start views: a fixed start stays put
# under a --frames run's empty input, faces its target, and is where R returns.
add_executable(camera_check tests/camera_check.cpp)
target_link_libraries(camera_check PRIVATE vsd::render)
vsd_warnings(camera_check)
add_test(NAME camera COMMAND camera_check)

# CPU checks of animation sampling on keyframes a file controls: the loader
# refusing times the evaluator's binary search cannot survive, and the evaluator
# staying inside its arrays whatever it is handed. Writes its own glTF files, so
# unlike the two below it needs no download and always runs.
add_executable(animation_check tests/animation_check.cpp)
target_link_libraries(animation_check PRIVATE vsd::render)
vsd_warnings(animation_check)
add_test(NAME animation COMMAND animation_check)

# CPU checks of meshes built in code: ModelBuilder's validation, sharing one
# upload between placements, and setObjectTransform reaching every copy of an
# instance - the shadow-pass twin of a transparent part included.
add_executable(model_builder_check tests/model_builder_check.cpp)
target_link_libraries(model_builder_check PRIVATE vsd::render)
vsd_warnings(model_builder_check)
add_test(NAME model_builder COMMAND model_builder_check)

# CPU checks of the property descriptions: lookup by class and field name,
# writes from text and in the field's own type, and the attribute strings a UI
# is built from.
add_executable(properties_check tests/properties_check.cpp)
target_link_libraries(properties_check PRIVATE vsd::render)
vsd_warnings(properties_check)
add_test(NAME properties COMMAND properties_check)

# CPU checks of frustum culling: a sphere that reaches any point a camera or a
# shadow face can see is never culled, bounding spheres hold their boxes under
# scale and shear, and a batch splits into the right runs of visible instances.
add_executable(culling_check tests/culling_check.cpp)
target_link_libraries(culling_check PRIVATE vsd::render)
vsd_warnings(culling_check)
add_test(NAME culling COMMAND culling_check)

# CPU checks of the material-variant switch. buildScene() and
# applySceneVariant() are pure CPU, which is what makes them testable at all.
add_executable(variant_check tests/variant_check.cpp)
target_link_libraries(variant_check PRIVATE vsd::render)
vsd_warnings(variant_check)
# The model half of the test needs the optional sample download. Without it the
# binary exits 77 and ctest reports the test SKIPPED rather than Passed - which
# matters more than it looks: buildScene() is reached only through that half, so
# on a default clone a plain green tick here would claim coverage of the variant
# tables and the batch scope that nothing actually ran.
add_test(NAME variants COMMAND variant_check
         "${CMAKE_CURRENT_SOURCE_DIR}/assets/models/gltf/ChronographWatch.glb")
set_tests_properties(variants PROPERTIES SKIP_RETURN_CODE 77)

# CPU checks of the shadow self-transmittance invariant across a frame. The
# scene layer keeps a transparent instance and its shadow-pass twin in step;
# what can still skew them is the order one frame reads the two arrays back in,
# and publishFrameInstances() is that order with no device attached - it takes
# raw InstanceData* destinations, which are the renderer's mapped buffers in the
# demo and plain vectors here.
add_executable(shadow_twin_check tests/shadow_twin_check.cpp)
target_link_libraries(shadow_twin_check PRIVATE vsd::render)
vsd_warnings(shadow_twin_check)
# Same optional half, same 77. The hand-built vehicle carries the invariant on
# every machine, so this one still checks something real without the download -
# but it never reaches buildScene either, so the run is reported as skipped.
add_test(NAME shadow_twins COMMAND shadow_twin_check
         "${CMAKE_CURRENT_SOURCE_DIR}/assets/models/gltf/ChronographWatch.glb")
set_tests_properties(shadow_twins PROPERTIES SKIP_RETURN_CODE 77)

# The one GPU test: draws the same frames with Renderer::render() on a headless
# Device and with Renderer::recordFrame() into an adopted engine's command
# buffers, reads both images back and compares them. No Vulkan device (a CI
# runner) exits 77, reported as skipped.
if(VSD_BUILD_EXAMPLES)
    add_test(NAME offscreen COMMAND vsd_offscreen)
    set_tests_properties(offscreen PROPERTIES SKIP_RETURN_CODE 77)
    # The same frames under the Khronos validation layer with synchronization
    # validation, failing on any error it reports. Skipped (77) when the layer
    # cannot be loaded. On macOS the loader finds the layer's manifest but the
    # library only through DYLD_LIBRARY_PATH, so the test is given its folder.
    add_test(NAME offscreen_validation COMMAND vsd_offscreen --strict-validation)
    set_tests_properties(offscreen_validation PROPERTIES SKIP_RETURN_CODE 77)
    # One shadow light: its six cube faces fit one multiview pass, so these run
    # the multiview shadow path where the device has it. On a CPU device (the
    # lavapipe Linux CI uses) vsd turns multiview off, and they check that the
    # per-face fallback draws instead. The plain one runs where the layer is
    # missing too.
    add_test(NAME offscreen_one_shadow COMMAND vsd_offscreen --shadow-lights 1)
    add_test(NAME offscreen_one_shadow_validation
             COMMAND vsd_offscreen --shadow-lights 1 --strict-validation)
    set_tests_properties(offscreen_one_shadow offscreen_one_shadow_validation
                         PROPERTIES SKIP_RETURN_CODE 77)
    if(APPLE)
        find_library(VSD_VALIDATION_LAYER_LIBRARY VkLayer_khronos_validation)
        if(VSD_VALIDATION_LAYER_LIBRARY)
            get_filename_component(VSD_VALIDATION_LAYER_DIR
                                   "${VSD_VALIDATION_LAYER_LIBRARY}" DIRECTORY)
            set_tests_properties(offscreen_validation offscreen_one_shadow_validation
                PROPERTIES ENVIRONMENT "DYLD_LIBRARY_PATH=${VSD_VALIDATION_LAYER_DIR}")
        endif()
    endif()
endif()
endif()
