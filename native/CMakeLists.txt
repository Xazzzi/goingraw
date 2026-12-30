cmake_minimum_required(VERSION 3.24)
project(goingraw_native CXX OBJCXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_OBJCXX_STANDARD 20)
get_filename_component(DEPS ../.deps ABSOLUTE)
set(SDK ${DEPS}/vulkan/macOS)

add_library(Vulkan-Headers INTERFACE)
target_include_directories(Vulkan-Headers INTERFACE ${SDK}/include)

set(CMAKE_POLICY_DEFAULT_CMP0077 NEW)
set(NVRHI_INSTALL OFF)
add_subdirectory(${DEPS}/nvrhi nvrhi EXCLUDE_FROM_ALL)

set(BUILD_WITH_SYSTEM_JSONCPP OFF)
set(CMAKE_DISABLE_FIND_PACKAGE_MetalTools ON)
add_subdirectory(${DEPS}/openxr openxr EXCLUDE_FROM_ALL)
set_target_properties(openxr_loader PROPERTIES LIBRARY_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR})

add_library(goingraw_native SHARED gr.cpp gr_scene.cpp gr_sky.cpp xr.cpp window.mm mirror.cpp mirror.mm font.mm image.mm audio.mm)
add_dependencies(goingraw_native openxr_loader)
target_include_directories(goingraw_native PRIVATE ${DEPS}/openxr/include)
target_compile_options(goingraw_native PRIVATE -fobjc-arc)
target_compile_definitions(goingraw_native PRIVATE
    VULKAN_HPP_DISPATCH_LOADER_DYNAMIC=1)
target_link_libraries(goingraw_native PRIVATE
    nvrhi_vk nvrhi Vulkan-Headers ${SDK}/lib/libvulkan.dylib
    "-framework Cocoa" "-framework QuartzCore" "-framework CoreText"
    "-framework CoreGraphics" "-framework ImageIO" "-framework AudioToolbox")
set_target_properties(goingraw_native PROPERTIES
    BUILD_WITH_INSTALL_RPATH ON INSTALL_RPATH @loader_path)
