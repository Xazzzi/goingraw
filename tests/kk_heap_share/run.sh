#!/bin/sh
# Builds and runs the heap sharing test on the KosmicKrisp bundled in Goingraw.app.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
sdk="$root/.deps/vulkan/macOS"
mkdir -p "$here/build"
clang++ -std=c++20 -O1 -g -fobjc-arc -Wall -Wextra -Wno-missing-field-initializers -I"$sdk/include" "$here/kk_heap_share.mm" \
    -L"$sdk/lib" -lvulkan -Wl,-rpath,"$sdk/lib" -framework Foundation -framework Metal \
    -o "$here/build/kk_heap_share"
export VK_DRIVER_FILES="$root/zig-out/Goingraw.app/Contents/Resources/vulkan/icd.d/libkosmickrisp_icd.json"
exec "$here/build/kk_heap_share" "$@"
