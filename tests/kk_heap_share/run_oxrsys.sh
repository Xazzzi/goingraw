#!/bin/sh
# usage: run_oxrsys.sh kosmickrisp|moltenvk
# Tests the patched OXRSys build in .deps/oxrsys/build. No runtime is registered.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
sdk="$root/.deps/vulkan/macOS"
oxr="$root/.deps/oxrsys"
deps="$oxr/build/_deps"
out="$here/build/$1"
mkdir -p "$out"
case "$1" in
kosmickrisp) export VK_DRIVER_FILES="$root/zig-out/Goingraw.app/Contents/Resources/vulkan/icd.d/libkosmickrisp_icd.json" ;;
moltenvk) export VK_DRIVER_FILES="$root/.deps/vulkan/Applications/vulkanCapsViewer.app/Contents/Resources/vulkan/icd.d/MoltenVK_icd.json" ;;
*) exit 64 ;;
esac

flags="-std=c++20 -O1 -g -Wall -Wextra -Wno-missing-field-initializers -DXR_USE_GRAPHICS_API_VULKAN \
    -DXR_USE_GRAPHICS_API_METAL -I$sdk/include -I$oxr/runtime/src -I$oxr/common -I$deps/openxr-src/include \
    -I$deps/openxr-build/include -I$deps/spdlog-src/include"
link="-L$sdk/lib -lvulkan -Wl,-rpath,$sdk/lib -framework Foundation -framework Metal"
src="$oxr/runtime/src"

clang++ $flags -DSPDLOG_COMPILED_LIB -c "$src/SwapchainMetal.mm" -o "$out/SwapchainMetal.o" &
clang++ $flags -fobjc-arc -c "$here/swapchain_pixels.mm" -o "$out/swapchain_pixels.o" &
clang++ $flags -fobjc-arc -c "$here/oxr_client.mm" -o "$out/oxr_client.o" &
for f in SwapchainVulkan SwapchainCommon Runtime VulkanDispatch; do
    clang++ $flags -DSPDLOG_COMPILED_LIB -c "$src/$f.cpp" -o "$out/$f.o" &
done
wait
clang++ "$out/swapchain_pixels.o" "$out/SwapchainMetal.o" "$out/SwapchainVulkan.o" "$out/SwapchainCommon.o" \
    "$out/Runtime.o" "$out/VulkanDispatch.o" "$deps/spdlog-build/libspdlog.a" $link -o "$out/swapchain_pixels"
clang++ "$out/oxr_client.o" -L"$deps/openxr-build/src/loader" -lopenxr_loader \
    -Wl,-rpath,"$deps/openxr-build/src/loader" $link -framework VideoToolbox -framework CoreMedia \
    -framework CoreVideo -o "$out/oxr_client"

export HOME="$out/home"
export XR_RUNTIME_JSON="$oxr/build/runtime/oxrsys-runtime.json"
mkdir -p "$HOME/Library/Application Support/OXRSys"
cat > "$HOME/Library/Application Support/OXRSys/oxrsys-runtime.toml" <<'T'
[streaming]
transport = "usb_adb"
render_device = "quest3_native"
resolution_scale = 1.0
bitrate_mbps = 150
abr_mode = "off"
T
"$out/swapchain_pixels"
"$out/oxr_client" v1
"$out/oxr_client" v2
