#!/bin/sh
# Streams goingraw's vr mode to a stand-in headset on this Mac, with Vulkan validation on.
# With --alone, a copy of the app runs once, without validation and unable to read this project or Homebrew.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
out="$here/build"
bundle="${GOINGRAW_APP:-$root/zig-out/Goingraw.app}"
alone=${1:-}
mkdir -p "$out"
clang++ -std=c++20 -O2 -g -fobjc-arc -Wall -Wextra -Wno-missing-field-initializers \
    -I"$root/tests/kk_heap_share" -I"$root/.deps/oxrsys/common" -I"$root/.deps/vulkan/macOS/include" \
    "$here/headset.mm" -L"$root/.deps/vulkan/macOS/lib" -lvulkan -Wl,-rpath,"$root/.deps/vulkan/macOS/lib" \
    -framework Foundation -framework Metal -framework CoreImage -framework CoreGraphics -framework VideoToolbox \
    -framework CoreMedia -framework CoreVideo -o "$out/headset"

# Its own HOME, settings and log keep the test away from the user's, and usb_adb keeps it on loopback.
config="$out/oxrsys.toml"
mkdir -p "$out/home"
export OXRSYS_LOG_DIR="$out"
# a headset on the cable must not join the test
export OXRSYS_ADB_PATH=/usr/bin/false
# the runtime's ports and this folder allow one run at a time
lock=/tmp/goingraw-vr-test.lock
until shlock -f "$lock" -p $$; do sleep 2; done
trap 'rm -f "$lock"' EXIT
rm -f "$out"/*.log "$out"/*.png "$out"/libraries-*.txt "$out/oxrsys-live.toml"

if [ "$alone" = --alone ]; then
    copy=$(cd "$(mktemp -d)" && pwd -P)
    trap 'rm -rf "$copy" "$lock"' EXIT
    cp -R "$bundle" "$copy/Goingraw.app"
    bundle="$copy/Goingraw.app"
    denied="(deny file-read* (subpath \"$root/.deps\") (subpath \"$root/zig-out\") (subpath \"$root/config\")
        (subpath \"/opt/homebrew\") (subpath \"/usr/local\"))"
else
    export VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation
    export GR_NVRHI_VALIDATION=1
    export VK_LAYER_PATH="$root/.deps/vulkan/macOS/share/vulkan/explicit_layer.d"
fi
app() {
    if [ "$alone" = --alone ]; then exec sandbox-exec -p "(version 1)(allow default)$denied" "$bundle/Contents/MacOS/goingraw" "$@"; fi
    exec "$bundle/Contents/MacOS/goingraw" "$@"
}

# usage: run display|current; the second as with a headset app that samples controllers at the current time
run() {
    log="$out/goingraw-$1.log"
    cat > "$config" <<'T'
[streaming]
transport = "usb_adb"
render_device = "quest3_native"
resolution_scale = 1.0
bitrate_mbps = 150
abr_mode = "off"
T
    [ "$1" = display ] || echo "controller_sample_time = \"$1\"" >> "$config"
    echo "== controller_sample_time = $1"
    HOME="$out/home" app vr --panel off --config "$config" > "$log" 2>&1 &
    app=$!
    (sleep 8; lsof -a -p "$app" -d txt -Fn | sed -n 's/^n//p') > "$out/libraries-$1.txt" &
    # nothing else stops goingraw if the headset crashes or goingraw ignores it
    (sleep 60; kill -KILL "$app" 2>/dev/null) > /dev/null 2>&1 &
    watchdog=$!
    VR_TEST_OUT="$out" "$out/headset" "$app" "$1" > "$out/headset-$1.log" || status=1
    cat "$out/headset-$1.log"
    wait "$app" || { echo "FAIL goingraw exited with $?"; status=1; }
    kill "$watchdog" 2>/dev/null || true
    grep -v '\[info\]' "$log" || true
    grep -qx "vr: settings from $config" "$log" || { echo "FAIL settings file not reported"; status=1; }
    grep -q "^vr: prediction strength 0.75 at " "$log" && grep -q "^vr: turn braking off at " "$log" &&
        grep -q "prediction_strength=0.75 prediction_braking=false" "$out/oxrsys-runtime.log" ||
        { echo "FAIL the panel's changes did not reach the runtime"; status=1; }
    cmp -s "$config" "$out/oxrsys-live.toml" && { echo "FAIL the settings copy is unchanged"; status=1; }
    if grep -q "unknown setting" "$log"; then echo "FAIL settings not understood"; status=1; fi
    states=$(sed -n 's/^vr: controller prediction \([a-z]*\).*/\1/p' "$log" | tr '\n' ' ')
    [ "$states" = "on " ] || { echo "FAIL prediction states: $states"; status=1; }
    if grep -qiE 'validation|VUID|nvrhi:' "$log"; then echo "FAIL validation messages"; status=1; fi
    grep -q "^$bundle/Contents/Frameworks/liboxrsys-runtime.dylib$" "$out/libraries-$1.txt" ||
        { echo "FAIL the bundled runtime is not loaded"; status=1; }
    if grep -vE "^($bundle|/System|/usr/lib|/usr/share|/private/var|/Library/Apple|$root/.deps/vulkan/macOS/lib/libVkLayer)" "$out/libraries-$1.txt"; then
        echo "FAIL loaded from outside the app"; status=1
    fi
    # A burst starts the stream. Then keyframes come every 2 s, the default, and at once when the headset asks.
    awk '
        { split($2, clock, /[:\]]/); t = clock[1] * 3600 + clock[2] * 60 + clock[3]; if (t < start) t += 86400 }
        /VideoEncoder: Initialized/ { start = last = t; count = asked = answered = 0; low = 99; high = 0 }
        /Keyframe requested/ { asked = t }
        / keyframe of / {
            gap = t - last
            last = t
            if (t - start < 0.5) next
            if (asked && !answered) { answered = t; next }
            count++
            if (gap < low) low = gap
            if (gap > high) high = gap
        }
        END {
            ok = count >= 10 && low > 1.9 && high < 2.1 && answered && answered - asked < 0.1
            printf "%s %d keyframes %.2f to %.2f s after the last one, a requested one after %.0f ms\n",
                ok ? "PASS" : "FAIL", count, low, high, (answered - asked) * 1000
            exit !ok
        }
    ' "$out/oxrsys-runtime.log" || status=1
    if grep -q 'ignores controller_sample_time' "$log"; then echo "FAIL headset app taken as unmodified"; status=1; fi
}

status=0
run display
if [ "$alone" = --alone ]; then
    rm -rf "$out/home/Library/Logs/Goingraw"
    # Its own settings may stream over the network, so this start has none.
    denied="$denied(deny network*)"
    (HOME="$out/home" OXRSYS_LOG_DIR= app vr) > "$out/default.log" 2>&1 &
    app=$!
    sleep 4
    kill -INT "$app"
    wait "$app" || true
    grep -x "vr: settings from $bundle/Contents/Resources/oxrsys.toml" "$out/default.log" ||
        { echo "FAIL the app's own settings are not used"; status=1; }
    [ -s "$out/home/Library/Logs/Goingraw/oxrsys-runtime.log" ] || { echo "FAIL no log in Library/Logs"; status=1; }
    codesign --verify --deep --strict "$bundle" || { echo "FAIL the app changed"; status=1; }
    [ "$status" = 0 ] && echo "ALL PASS"
    exit "$status"
fi
run current

[ "$status" = 0 ] && echo "ALL PASS"
exit "$status"
