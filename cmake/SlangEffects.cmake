# slang-effects (https://github.com/bagobor/slang-effects): sfxc, which cooks
# shaders/vsd.slang into a package of code, bindings, vertex inputs and render
# state, and sfx::vk, which makes the pipelines from it. It fetches the pinned
# Slang SDK for the cooker itself, or uses -DSLANG_ROOT=<sdk>.
#
# To work on both together, point the build at a local checkout:
#     cmake -S . -B build -DFETCHCONTENT_SOURCE_DIR_SLANG_EFFECTS=../slang-effects
include(FetchContent)

# Only the cooker and the Vulkan runtime.
set(SFX_BUILD_TESTS OFF)
set(SFX_BUILD_MTL   OFF)
set(SFX_BUILD_VK    ON)
set(SFX_BUILD_COOKER ON)

FetchContent_Declare(slang_effects
    GIT_REPOSITORY https://github.com/bagobor/slang-effects.git
    GIT_TAG        08f4893f2f1cd359a8ad22edc1ffc10d358422fe)
FetchContent_MakeAvailable(slang_effects)
