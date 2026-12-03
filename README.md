# vsd-render

[![CI](https://github.com/bagobor/vsd-render/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/bagobor/vsd-render/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![C++23](https://img.shields.io/badge/C%2B%2B-23-00599C.svg?logo=cplusplus&logoColor=white)](https://en.cppreference.com/w/cpp/23)
[![Vulkan 1.1](https://img.shields.io/badge/Vulkan-1.1-AC162C.svg?logo=vulkan&logoColor=white)](https://www.vulkan.org/)
[![Slang](https://img.shields.io/badge/shaders-Slang-5C2D91.svg)](https://github.com/shader-slang/slang)
![Platforms](https://img.shields.io/badge/platforms-Linux%20%7C%20Windows%20%7C%20macOS-lightgrey.svg)

A Vulkan renderer for meshes with materials, as a static library you add to
your own program: CMake target `vsd::render`, namespace `vsd`.

![vsd_mesh_viewer](docs/mesh-viewer.png)

*[`examples/mesh_viewer`](examples/mesh_viewer/main.cpp): a torus and a
checker texture built in code, a frosted glass panel, built-in primitives, two
shadow-casting point lights.*

## What it does

- **Meshes and materials:** glTF 2.0 files (`.gltf`, `.glb`, with
  `KHR_materials_variants`, node animation), built-in primitives, and meshes
  built in code with `vsd::ModelBuilder`. Metallic-roughness PBR with base
  colour, metallic-roughness, normal, occlusion and emissive maps.
- **Lighting:** up to 8 point lights, the first ones casting omnidirectional
  shadows through a cube map array, drawn in one multiview pass where the GPU
  allows.
- **Transparency:** coloured, partial shadows from transparent surfaces, and
  frosted glass that softens its shadow and blurs what is seen through it.
- **Output:** HDR scene target tonemapped once, optional HDR10 or extended
  linear output, MSAA, physically based depth of field.
- **Speed:** every mesh optimised with
  [meshoptimizer](https://github.com/zeux/meshoptimizer) when the scene is
  built, CPU frustum culling for the camera and every shadow pass.
- **Targets:** a swapchain, images you own (`render()`), or another engine's
  command buffer (`recordFrame()`) on a `VkDevice` it created.
- **Editing:** move objects, edit materials and switch variants after
  construction. Every type is described with
  [cpp-props-nonintrusive](https://github.com/bagobor/cpp-props-nonintrusive),
  so a UI or a settings file can list and edit fields by name;
  `vsd/imgui_properties.hpp` builds Dear ImGui widgets from those descriptions.
- **Checks:** Khronos validation with synchronization checks (and GPU-assisted
  validation off Apple), an error count a test can fail on.

No window system and no UI inside: you bring the surface (GLFW in the example)
and may draw your own UI over the result.

## Using it

```cmake
include(FetchContent)
FetchContent_Declare(vsd_render
    GIT_REPOSITORY https://github.com/bagobor/vsd-render.git
    GIT_TAG        main)               # pin a commit for reproducible builds
FetchContent_MakeAvailable(vsd_render)

add_executable(my_app main.cpp)
target_link_libraries(my_app PRIVATE vsd::render glfw)
vsd_copy_shaders(my_app)               # puts shaders/ next to the executable
```

```cpp
vsd::ModelBuilder builder;
builder.addPart(vertices, indices, material);
vsd::SceneObject object;
object.mesh  = builder.build();
object.model = glm::translate(glm::mat4(1.0f), {0, 1, 0});

vsd::Device    device(config, glfwInstanceExtensions, makeSurface);
vsd::Swapchain swapchain(device, extent, config.vsync, /*hdr*/ false);
vsd::Renderer  renderer(device, swapchain, config, vsd::buildScene("level", {object}),
                        framebufferExtent);
// every frame:
renderer.drawFrame(frame);             // view, projection, lights, exposure
```

[docs/library.md](docs/library.md) is the guide: the classes and their
lifetimes, scenes and materials, meshes in code, editing after construction,
properties, drawing without a swapchain, overlays, drawing into the scene, culling and validation.

[vulkan-shadow-demo](https://github.com/bagobor/vulkan-shadow-demo) is a larger
program built on it, with JSON scenes, an ImGui panel and a browser version.

## Building

Requirements:

- CMake 3.24+, and a C++23 compiler: GCC 13+, Clang 17+ or MSVC 19.35+.
- The Vulkan headers and loader. The renderer needs the `imageCubeArray`
  device feature and 18 sampled images per fragment stage; MoltenVK works on
  macOS.
- [slang-effects](https://github.com/bagobor/slang-effects), fetched at a
  pinned commit: its `sfxc` cooks `shaders/vsd.slang` into shader packages and
  `sfx::vk` builds the pipelines from them. `sfxc` needs the
  [Slang](https://github.com/shader-slang/slang) SDK: `-DSLANG_ROOT=<sdk>`, or
  the pinned prebuilt release is downloaded into the build tree and
  checksum-verified.

GLM, nlohmann/json, cgltf, stb_image, cpp-props-nonintrusive and meshoptimizer
are found or fetched at pinned versions; GLFW too, for the examples.

On macOS:

```bash
brew install cmake ninja glfw molten-vk vulkan-headers vulkan-loader vulkan-validationlayers
```

On Debian/Ubuntu:

```bash
sudo apt install cmake ninja-build build-essential libglfw3-dev libglm-dev libvulkan-dev vulkan-validationlayers
```

Build, test and run the examples:

```bash
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release && cmake --build build
```

```bash
ctest --test-dir build --output-on-failure
```

```bash
./build/examples/mesh_viewer/vsd_mesh_viewer
```

Two tests load a Khronos sample model and report SKIPPED without it; configure
with `-DVSD_SAMPLE_MODELS=ON` to download it (CC BY 4.0, pinned and
hash-checked). The `offscreen` and `offscreen_validation` tests need a Vulkan
device, and the second one the validation layer; each is skipped where that is
missing. On macOS the layer's library is found only through
`DYLD_LIBRARY_PATH`, which CMake sets for that test.

## Licence

MIT, see [LICENSE](LICENSE). The renderer started as part of
[vulkan-shadow-demo](https://github.com/bagobor/vulkan-shadow-demo); this
repository keeps the history of its files.
