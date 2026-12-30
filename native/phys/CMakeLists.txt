cmake_minimum_required(VERSION 3.24)
project(goingraw_phys CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
get_filename_component(DEPS ../../.deps ABSOLUTE)

set(CMAKE_POLICY_DEFAULT_CMP0077 NEW)
foreach(option ENABLE_OBJECT_STREAM ENABLE_INSTALL ENABLE_ALL_WARNINGS GENERATE_DEBUG_SYMBOLS
        DEBUG_RENDERER_IN_DEBUG_AND_RELEASE PROFILER_IN_DEBUG_AND_RELEASE FLOATING_POINT_EXCEPTIONS_ENABLED
        JPH_USE_VK JPH_USE_MTL JPH_USE_CPU_COMPUTE)
    set(${option} OFF)
endforeach()
add_subdirectory(${DEPS}/jolt/Build jolt EXCLUDE_FROM_ALL)

add_library(goingraw_phys SHARED phys.cpp contacts.cpp)
target_link_libraries(goingraw_phys PRIVATE Jolt)
target_compile_options(goingraw_phys PRIVATE -Wall -fno-rtti -fno-exceptions)
set_target_properties(goingraw_phys PROPERTIES
    INTERPROCEDURAL_OPTIMIZATION ON
    BUILD_WITH_INSTALL_RPATH ON INSTALL_RPATH @loader_path)
