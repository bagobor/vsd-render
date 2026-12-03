# Using the renderer in another project

Everything under `src/vsd/` builds as one static library, `vsd::render`: the
Vulkan device and swapchain, the renderer with its shadows, transparency,
frosted glass, HDR and depth of field, the scene builder, the glTF loader and a
builder for meshes made in code.
[vulkan-shadow-demo](https://github.com/bagobor/vulkan-shadow-demo), with its
JSON scenes, ImGui panel and browser build, is a program built on it.

[`examples/mesh_viewer`](../examples/mesh_viewer/main.cpp) is a complete program
of about 250 lines that uses nothing else from this repository.
[`examples/offscreen`](../examples/offscreen/main.cpp) draws with no window at
all, into images it owns and into another engine's command buffers (see
[Without a swapchain](#without-a-swapchain)).

## Adding it to a CMake project

```cmake
include(FetchContent)
FetchContent_Declare(vsd_render
    GIT_REPOSITORY https://github.com/bagobor/vsd-render.git
    GIT_TAG        main)            # pin a commit for reproducible builds
FetchContent_MakeAvailable(vsd_render)  # or add_subdirectory(path/to/vsd-render)

add_executable(my_app main.cpp)
target_link_libraries(my_app PRIVATE vsd::render glfw)
vsd_copy_shaders(my_app)            # puts shaders/ next to the executable
```

Included as a subproject, it builds only the library and its compiled shaders:
the examples and the tests are off (`VSD_BUILD_EXAMPLES`, `VSD_BUILD_TESTS`),
and neither GLFW nor Dear ImGui is fetched (set `VSD_FETCH_IMGUI` on to get
the pinned Dear ImGui for `vsd/imgui_properties.hpp`). Bring your own windowing; GLFW is what the example uses. The library
needs the Vulkan SDK headers and loader, links `Vulkan::Vulkan` and `glm::glm`
publicly, and builds as C++23 while asking only C++20 of the code that
includes it. CMake 3.24 or newer. slang-effects and the Slang SDK are fetched
as the [README](../README.md#building) describes.

A program with JSON scene files can set `VSD_ASSET_DIR` to its asset folder;
`vsd::loadSceneFile` then also looks in `<VSD_ASSET_DIR>/scenes`, wherever the
program is started from.

Headers are included as `<vsd/renderer.hpp>`, `<vsd/model_builder.hpp>` and so
on; everything is in namespace `vsd`.

### Shaders at run time

The renderer loads `vsd.sfxpkg` (or `vsd_single.sfxpkg` on a device without
multiview), the shader packages sfxc cooks from `shaders/vsd.slang`, at
construction. It looks, in order, in `Config::shaderDir` (and only
there, if set), `$VSD_SHADER_DIR`, the build tree it was compiled in,
`./shaders` and `./build/shaders`. `vsd_copy_shaders(target)` copies them to
`$<TARGET_FILE_DIR:target>/shaders` after every build; for an installed program
copy that folder and point `Config::shaderDir` at it.

## The pieces

| Class | Owns | Lifetime |
| --- | --- | --- |
| `vsd::Device` | instance, surface, physical and logical device, queues, command pool (or only the pool, for a device it adopts) | the whole program |
| `vsd::Swapchain` | swapchain images and views (not needed without a window) | the window |
| `vsd::Renderer` | every pass, pipeline and buffer, and the scene's GPU copies | one scene |

Destroy them in reverse order. `~Renderer` waits for the GPU.

```cpp
vsd::Config config;
config.ui             = false;  // the library has no UI of its own
config.dynamicObjects = true;   // if you will move objects (see below)
config.lightCount = config.shadowLightCount = 2;

vsd::Device device(config, glfwInstanceExtensions,
                   [window](VkInstance instance) {
                       VkSurfaceKHR surface;
                       VK_CHECK(glfwCreateWindowSurface(instance, window, nullptr, &surface));
                       return surface;
                   });
vsd::Swapchain swapchain(device, framebufferExtent(), config.vsync, /*hdr*/ false);
vsd::Renderer  renderer(device, swapchain, config, vsd::buildScene("level", objects),
                        framebufferExtent);   // called again when the window resizes
```

`Device` takes a surface factory rather than a window, so it does not depend on
GLFW. Forward window resizes with `renderer.notifyResize()`.

### Each frame

```cpp
vsd::FrameContext frame;
frame.view      = camera.view();
frame.proj      = camera.projection(aspect);   // Vulkan clip space, Y flipped
frame.cameraPos = camera.position();
frame.lights[0] = {.position = {3, 8, 2}, .color = {1, 0.95f, 0.85f}, .intensity = 3};
frame.exposure  = 1.0f;
renderer.drawFrame(frame);                     // acquires, renders, presents
```

Only the first `Config::lightCount` lights are read, and the first
`Config::shadowLightCount` of them cast shadows (point lights, cube shadow
maps). Ambient light, exposure, the animation clock and depth of field settings
also arrive per frame. `vsd::Camera` is an optional orbit/fly camera; any
`view` and `proj` will do as long as `proj` has the Y flip
(`proj[1][1] *= -1`) and a 0..1 depth range (`GLM_FORCE_DEPTH_ZERO_TO_ONE`,
which `vsd/vk_common.hpp` defines).

## Scenes: meshes and materials

A scene is a list of `vsd::SceneObject`s turned into GPU-ready arrays by
`vsd::buildScene(name, objects)`. Each object is placed by its `model` matrix
and is one of:

- a built-in primitive: `primitive = vsd::Primitive::Box`, `Sphere`, `Cylinder`
  or `Plane`;
- a glTF 2.0 file: `modelPath = "assets/chair.glb"`, with its own materials and
  textures unless `materialGiven` is set;
- a mesh built in code: `mesh = builder.build()`.

Objects that name the same file, or hold the same `mesh` pointer, share one
upload of the geometry and textures.

### Materials

```cpp
vsd::Material m;
m.color        = {0.8f, 0.2f, 0.1f};  // linear base colour
m.metallic     = 0.0f;
m.roughness    = 0.4f;
m.transparency = 0.0f;                // > 0 goes through the transparent path
m.blur         = 0.0f;                // frosting, for transparent surfaces
```

Transparent surfaces cast coloured, partial shadows and, when blurred, soften
them and blur what is seen through them. Textures follow glTF's
metallic-roughness model: base colour, metallic-roughness, normal, occlusion and
emissive maps, each with its own sampler and UV set, and the material's numbers
multiply the maps.

### Meshes built in code

```cpp
vsd::ModelBuilder builder;
const int32_t image = builder.addImage(256, 256, rgbaPixels, "bricks");  // RGBA8
vsd::MaterialTextures maps;
maps.slots[vsd::MaterialTextures::BaseColor].image = image;
const uint32_t textured = builder.addTextureSet(maps);

vsd::computeNormals(vertices, indices);           // if you have none
builder.addPart(vertices, indices, material, textured, "brick wall");
builder.addPart(glassVertices, glassIndices, glass);  // untextured, transparent

vsd::SceneObject wall;
wall.mesh  = builder.build();       // std::shared_ptr<const vsd::Model>
wall.model = glm::translate(glm::mat4(1.0f), {0, 0, -5});
```

`vsd::Vertex` is a position, a normal and two UV sets (`uv.xy`, `uv.zw`). Indices
are a triangle list, wound counter-clockwise as seen from the front. A model
can have any number of parts, each with its own material and texture set; parts
sharing a texture set are drawn in one batch. The builder refuses (with
`std::invalid_argument`) an image of the wrong size, a texture set naming an
image it was not given, and indices that are not a triangle list or point past
the vertices.

A file can be loaded the same way and adjusted before placing it:
`auto model = std::make_shared<vsd::Model>(vsd::loadGltfFile(path));`.

Every mesh, from a file, a primitive or the builder, goes through
[meshoptimizer](https://github.com/zeux/meshoptimizer) as the scene is built:
identical vertices are merged, unused ones dropped, triangles reordered for the
post-transform cache and vertices for fetch order. The triangles and their
winding stay the same, so this changes only how fast they are drawn; index
counts are unchanged and vertex counts can only fall.

## Changing things after construction

| Call | Does | Needs |
| --- | --- | --- |
| `renderer.setObjectTransform(object, matrix)` | moves object `object` (its index in the list given to `buildScene`), every part and shadow copy | `Config::dynamicObjects` (or `ui`, or an animated scene) |
| `renderer.editMaterial(index, material)` | changes one material's colour, metallic, roughness and blur; not transparency | per-frame instance buffers, as above; throws `std::logic_error` without them |
| `renderer.selectVariant(set, variant)` | switches a `KHR_materials_variants` set | as above, and throws the same way |
| `renderer.requestScreenshot(path)` | writes the next frame to a BMP | |
| `vsd::pickScene(scene, vsd::cameraRay(...))` | CPU raycast against what is drawn | |

What a scene contains decides which passes the renderer builds: transparency,
frosted glass and refraction each add passes only when some object needs them.
Adding or removing objects or materials is `renderer.setScene(newScene)`: it
waits for the GPU, replaces the meshes, materials, textures and instance
buffers, and keeps the passes, pipelines, swapchain and every hook set on the
renderer. It is several times cheaper than building a new `Renderer`. The
passes depend on the scene, so `setScene()` throws `std::invalid_argument`
when the new scene differs from the current one in whether any material is
transparent or frosted; build a new `Renderer` then, keeping the `Device` and
`Swapchain`.

## Properties: editing by name

The library's editable types are described with
[cpp-props-nonintrusive](https://github.com/bagobor/cpp-props-nonintrusive)
(fetched with the library, target `props::props`), so a UI, a console or a
settings file can list, read and change their fields by name without code for
each type:

```cpp
#include "vsd/properties.hpp"

vsd::registerProperties();   // once; later calls do nothing
const props::property& p = props::registry::get<vsd::Material>("roughness");
p.set(&material, 0.25f);      // or p.set(&material, "0.25")

for (const props::property* q : vsd::orderedProperties<vsd::Material>()) {
    const vsd::PropertyAttributes a = vsd::propertyAttributes(*q);
    // a.label, a.min, a.max, a.help, a.fixed ... pick a widget
}
```

| Class name | Properties |
| --- | --- |
| `vsd::Material` | colour, metallic, roughness, transparency, frost (`blur`) |
| `vsd::LightState` | position, colour, intensity |
| `vsd::FrameContext` | ambient colour and intensity, exposure, animation time |
| `vsd::DofSettings` | the lens and bokeh controls |
| `vsd::Config` | the renderer settings; all `fixed=1` |

A class can also be found by its name, `props::registry::find("vsd::Config")`,
and bound to an object with `.bind(&config)`.

Each property carries an attribute string, `key=value;key=value`, parsed by
`vsd::propertyAttributes`:

| Key | Means |
| --- | --- |
| `label` | what to call it on screen (otherwise the field name) |
| `help` | a sentence for a tooltip |
| `min`, `max` | limits; with both, a slider |
| `step` | drag speed when there are not both limits |
| `format` | printf format, e.g. `%.2f m` |
| `log=1` | a logarithmic slider |
| `editor=color` | a `glm::vec3` that is a linear RGB colour |
| `hdr=1` | a colour that may exceed 1 |
| `fixed=1` | read when the `Renderer` is built; changing it later does nothing until a new one is made |
| `order` | position in a panel |

props itself lists a class's properties by name; `vsd::orderedProperties<T>()`
sorts them by `order`, which `registerProperties()` numbers in declaration
order. `glm::vec3` values are read and written in their own type
(`get<T, glm::vec3>`, `set(&object, glm::vec3{...})`); they have no text form.

### A Dear ImGui panel

[`src/vsd/imgui_properties.hpp`](../src/vsd/imgui_properties.hpp) builds Dear
ImGui widgets from those attributes. It is header-only and not part of
`vsd::render`, which has no UI; include it from code that already builds ImGui.

```cpp
#include "vsd/imgui_properties.hpp"

vsd::Material edited = renderer.scene().materials[index].material;
vsd::ui::PropertyEditOptions options;
options.lockFixed = true;   // grey out fixed=1 ones, with their help as the reason
if (vsd::ui::editProperties(edited, options)) renderer.editMaterial(index, edited);
```

`options.disabledReason` can grey out one property with a tooltip of your own;
vulkan-shadow-demo uses it for frost on a surface nothing in the run reads it
from. Your
own classes work too: register them with `props::registry::class_<T>()` and the
same keys.

## Without a swapchain

The renderer can also draw into images you own, with no window, surface or
swapchain. Construct it with a `vsd::RenderTarget` instead of a swapchain:

```cpp
vsd::RenderTarget target;
target.format      = VK_FORMAT_R8G8B8A8_SRGB;  // a colour attachment format that suits colorMode
target.extent      = {1280, 720};
target.finalLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;  // where the frame leaves it
target.colorMode   = vsd::ColorMode::Srgb;     // what the tonemap writes
vsd::Renderer renderer(device, config, vsd::buildScene("level", objects), target);
```

The format has to suit the colour mode, or the constructor throws: `Srgb`
needs an `_SRGB` format (the hardware does the gamma encode), `ExtendedLinear`
a float one and `Hdr10` a 10-bit UNORM one.

Every frame goes into a `vsd::TargetImage{image, view}`: an image of that
format and extent with `COLOR_ATTACHMENT` usage, plus whatever its next user
needs (`SAMPLED`, `TRANSFER_SRC`), and a 2D view of it. The frame overwrites the
whole image, so its layout and contents before the frame do not matter. It ends
in `finalLayout`. Pass a different image each frame or the same one; the
renderer keeps no reference to it between calls.

There are two ways to draw a frame.

**`render(frame, image)`** records the frame into the renderer's own command
buffer and submits it to the device's graphics queue. It does not wait;
`finish()` does. Anything you submit to that queue afterwards sees the
finished image. Use this with a device made for the purpose, including a
headless one:

```cpp
vsd::Device device(config);        // no surface, no swapchain extension
// ... renderer as above ...
renderer.render(frame, {image, view});
renderer.finish();
// copy or sample `image`
```

**`recordFrame(cmd, frame, image)`** records the same commands into a command
buffer you are recording, outside a render pass, and submits nothing. Put your
own work before and after it and submit when you like, to a queue of the
device's graphics family. When the command buffer has run, the image is in
`finalLayout`. The render pass ends with a dependency to everything after it
(`ALL_COMMANDS`, memory read and write), so later commands in the same buffer,
or in later submissions, can use the image with no barrier of their own.
`recordFrame` changes no other state you could rely on: it binds its own
pipelines and descriptor sets.

For that, the renderer's resources must live on your engine's `VkDevice`, so
adopt it rather than creating a second one:

```cpp
vsd::ExternalDevice external;
external.instance         = engineInstance;
external.physicalDevice   = enginePhysicalDevice;
external.device           = engineDevice;
external.queueFamily      = graphicsFamily;
external.queue            = graphicsQueue;     // used at construction for uploads
external.enabledFeatures  = featuresYouEnabled;
external.multiviewEnabled = multiviewEnabled;  // VkPhysicalDeviceMultiviewFeatures
vsd::Device device(external);  // destroys only the command pool it makes
```

An adopted device needs an instance created for Vulkan 1.1 or later and the
`imageCubeArray` feature; the constructor throws `std::invalid_argument` without
that feature or when the family has no graphics. It uses `independentBlend`,
`samplerAnisotropy` and multiview when you enabled them and goes without when
you did not (without multiview the shadow pass draws each cube face in its own
pass). On a CPU device (`VK_PHYSICAL_DEVICE_TYPE_CPU`, such as lavapipe) it
never uses multiview, enabled or not: Mesa's lavapipe crashes on the multiview
shadow pass. On a portability driver such as MoltenVK, enable
`VK_KHR_portability_subset` as the spec requires. The queue is used during
construction and by `render()`; don't use it from another thread meanwhile.

**Frames in flight.** The renderer keeps `Renderer::kFramesInFlight` (2) sets
of per-frame buffers and uses them in turn. `render()` fences its own
submissions. `recordFrame()` cannot see your fences, so it asks one thing:
when you call it, the command buffer from `kFramesInFlight` calls earlier has
finished on the GPU. An engine that waits on frame N-2's fence before
recording frame N already does this.

**Resizing.** `setTargetExtent(extent)` rebuilds what is sized to the target
(depth, colour and depth of field images). It waits for the device to go idle,
so call it between frames with nothing from `recordFrame()` left unsubmitted.
On a device adopted from your engine that wait is `vkDeviceWaitIdle`, which
Vulkan only allows while no other thread uses any of the device's queues (the
renderer's destructor does the same). The format and `finalLayout` stay, and so does `overlayRenderPass()`, so an
overlay keeps working.

Overlays (below) work the same way: they are recorded into the final pass before
the image is left in `finalLayout`. `requestScreenshot()` only captures
`drawFrame()`; without a swapchain, copy the image yourself, as
[`examples/offscreen`](../examples/offscreen/main.cpp) does. That program draws
the same frames both ways, with `render()` on a headless device and with
`recordFrame()` in a small stand-in engine, and checks that the two images match
byte for byte. ctest runs it as the `offscreen` test, which is skipped where
there is no Vulkan device. A program that only draws offscreen links
`vsd::render` alone, without GLFW.

## Drawing on top: UI and debug overlays

```cpp
renderer.setOverlay([](VkCommandBuffer cmd) {
    ImGui_ImplVulkan_RenderDrawData(ImGui::GetDrawData(), cmd);
});
```

The overlay is recorded inside the final pass, after tonemapping and before
present (or before the image is left in its final layout, without a swapchain),
so it is neither tonemapped nor exposed. Pipelines it binds are built
against `renderer.overlayRenderPass()`, subpass 0, one sample. That pass belongs
to the renderer, so an overlay backend is initialised after creating a renderer
and shut down before destroying it; vulkan-shadow-demo's
[`src/app.cpp`](https://github.com/bagobor/vulkan-shadow-demo/blob/main/src/app.cpp)
(`startUiBackend` / `stopUiBackend`) does this for its panel.

## Drawing into the scene

An overlay sits on top of the finished picture. Geometry that belongs in the
world (particles, effects, debug lines that should hide behind walls) goes
into the scene instead:

```cpp
const vsd::Renderer::SceneDrawTarget target = renderer.sceneDrawTarget();
// build pipelines for target.renderPass, subpass target.subpass,
// target.samples samples, colour target.colorFormat, depth target.depthFormat
renderer.setSceneDraw([&](VkCommandBuffer cmd) {
    vkCmdBindPipeline(cmd, VK_PIPELINE_BIND_POINT_GRAPHICS, particlePipeline);
    // ... your own descriptor sets, buffers and draws
});
```

The recorder runs at the end of the scene, after the transparent surfaces,
with the viewport and scissor set to the whole target and nothing else bound
that it can rely on. It draws into the linear HDR colour target and tests
against the scene's depth buffer, so what it draws is hidden by the scene's
surfaces, blends over everything the renderer drew, and is exposed and
tonemapped with the rest of the frame. It casts no shadows and is not seen
through frosted glass. Write linear colour; values over 1 are fine.

`sceneDrawTarget()` is fixed for a renderer's lifetime. Two renderers built
with the same `Config` on the same device, whose scenes agree on whether any
material is transparent or frosted, return compatible passes, so pipelines
built for one also draw in the other: a program that rebuilds its renderer for
a new scene can keep its pipelines. `examples/offscreen` checks that a scene
draw lands where it should and nowhere else.

### Casting shadows from your own geometry

What the scene draw puts in the world casts no shadow on its own. To make it
cast, also draw it into the shadow cube maps:

```cpp
const vsd::Renderer::ShadowDrawTarget st = renderer.shadowDrawTarget();
// depth-only-style pipelines for st.renderPass, subpass st.subpass, with
// st.colorAttachmentCount colour attachments of st.colorFormat (write R only,
// the rest masked off) and depth st.depthFormat, compare LESS, no culling
renderer.setShadowDraw([&](VkCommandBuffer cmd, const vsd::Renderer::ShadowDrawContext& c) {
    // c.faceViewProj[v] is face v's view-projection; light v / 6 sits at
    // c.lightPos[v / 6].xyz with far plane .w. With st.multiview the call
    // covers every face (c.view == UINT32_MAX, pick the face by gl_ViewIndex);
    // otherwise it runs once per face with c.view set.
});
```

The fragment shader writes `clamp(length(world - lightPos.xyz) / lightPos.w,
0, 1)` into the first attachment's red channel, which is what the renderer's
own casters write. The recorder runs after the renderer's opaque casters and
before its transparent ones, so glass behind your geometry cannot tint it,
only when some light casts shadows, with the viewport set to the face.
`examples/offscreen` checks the call count and the context it gets.

Two more per-program settings go with it: `FrameContext::skyColor` is the
background and the colour fog fades towards, and `Config::lightMarkers = false`
hides the small box the renderer draws at each light.

### Sharing cgltf and stb_image

The library compiles cgltf's and stb_image's implementations. A program that
compiles them itself sets `VSD_THIRD_PARTY_IMPLEMENTATIONS` off before adding
the library, so the two copies do not collide at link time; the library then
uses the program's (cgltf v1.15 or a compatible version, and stb_image 2.x).
The program's stb_image configuration then decides which image formats load:
the library's own build turns off PSD, HDR, PIC and PNM so that a glTF image
in a format glTF does not allow is an error, but those defines cannot reach an
implementation compiled elsewhere.

## Culling and validation

```cpp
config.frustumCulling = true;   // the default
// ... after a frame:
const vsd::Renderer::CullStats& cull = renderer.cullStats();
// cull.cameraDrawn / cameraCulled, cull.shadowDrawn / shadowCulled (instances)
```

Each frame the renderer tests every instance's bounding sphere against the
camera frustum and against each shadow-casting light's reach, and draws only
the runs of instances that pass. The instance buffers are not rewritten: a
batch of instances becomes several draws over its visible runs. With multiview
shadows one list serves all six faces of every light (an instance is kept if it
is inside any light's cube); with a pass per face each face has its own
frustum. The tests are conservative, so a frame is byte-identical with culling
on or off. Transparent objects and their coloured shadows are culled the same way. Culling runs
on the CPU in `updateUniforms`, after this frame's matrices are known, so
objects moved with `setObjectTransform` are culled where they now are.

Validation is set up by the device:

| `Config` field | Default | Effect |
| --- | --- | --- |
| `validation` | `false` | loads `VK_LAYER_KHRONOS_validation` and a debug messenger |
| `syncValidation` | `true` | adds synchronization validation (missing barriers, hazards) |
| `gpuValidation` | `false` | adds GPU-assisted validation (out-of-bounds descriptor and buffer use); ignored on Apple, where MoltenVK cannot compile the instrumented shaders |

`device.validationActive()` says whether the layer actually loaded, and
`device.validationErrorCount()` counts the errors it has reported so far; a test
can render, then fail on any. `vsd_offscreen --strict-validation` does this for
both of its drawing modes, and ctest runs it as `offscreen_validation`, skipped
(exit 77) where the layer cannot be loaded. A device adopted with
`ExternalDevice` has no messenger of its own: the engine that made the instance
watches it.

## Limits

- Geometry drawn with `setSceneDraw()` is not lit, shadowed or culled by the
  renderer; it is the recorder's own. It casts shadows only through
  `setShadowDraw()`.
- One render target per renderer: one format, one extent at a time, and either
  a swapchain or caller images, chosen at construction.
- `recordFrame()` needs the command buffer on a queue of the adopted device's
  graphics family; the renderer does no queue family ownership transfers.
- Vulkan 1.1, one graphics queue, one renderer per device at a time.
- Point lights only; at most `vsd::kMaxLights` (`frame_types.hpp`).
- The scene's material count and texture sets change only with `setScene()`.
