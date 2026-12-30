#!/bin/sh
# Fetches pinned dependencies into .deps. Running it accepts the LunarG SDK licenses.
set -eu
cd "$(dirname "$0")/.."

SDK_VERSION=1.4.370.0
SDK_SHA=9129b49478ec1712354b67b48bc862875cde6616eb8477a994c41b3d8aac8348
NVRHI_COMMIT=648f745142a929a1a61c91799a3be1f6969bbcf8
# release-1.1.57
OPENXR_COMMIT=5d33a1f05d8e6a9a34d49c35048a9fb421ca74fb
# 1.3.0
OXRSYS_COMMIT=bacca67c767b6f0d06ab85eb6b3c7b942a719b5e

mkdir -p .deps

if [ ! -d .deps/vulkan ]; then
    tmp=$(mktemp -d)
    curl -fL -o "$tmp/sdk.zip" "https://sdk.lunarg.com/sdk/download/$SDK_VERSION/mac/vulkan_sdk.zip"
    echo "$SDK_SHA  $tmp/sdk.zip" | shasum -a 256 -c -
    unzip -q "$tmp/sdk.zip" -d "$tmp"
    "$tmp"/vulkansdk-macOS-*.app/Contents/MacOS/vulkansdk-macOS-* --root "$PWD/.deps/vulkan" \
        --accept-licenses --default-answer --confirm-command install com.lunarg.vulkan.core
    rm -rf "$tmp"
fi

# v5.7.0
JOLT_COMMIT=cf16769bb0ede9c45d57d06068ff0689e9702f5c

fetch() {
    [ -d "$1" ] && return
    git init -q "$1"
    git -C "$1" fetch -q --depth 1 "$2" "$3"
    git -C "$1" checkout -q FETCH_HEAD
}

fetch .deps/nvrhi https://github.com/NVIDIA-RTX/NVRHI "$NVRHI_COMMIT"
fetch .deps/openxr https://github.com/KhronosGroup/OpenXR-SDK "$OPENXR_COMMIT"
fetch .deps/jolt https://github.com/jrouwe/JoltPhysics "$JOLT_COMMIT"

# Poly Haven, CC0: the materials of the ground and of bark, 1k colour, normal and roughness
while read -r sha name; do
    file=.deps/assets/terrain/$name.jpg
    [ -f "$file" ] && continue
    id=${name%_diff}
    id=${id%_nor_gl}
    id=${id%_rough}
    tmp=$(mktemp -d)
    curl -fL -o "$tmp/map.jpg" "https://dl.polyhaven.org/file/ph-assets/Textures/jpg/1k/$id/${name}_1k.jpg"
    echo "$sha  $tmp/map.jpg" | shasum -a 256 -c -
    mkdir -p .deps/assets/terrain
    mv "$tmp/map.jpg" "$file"
    rm -rf "$tmp"
done <<'MAPS'
cfa40bc9d9417d1852db8753a8d5917f110c40101179f63543c382e39bc05e4a leafy_grass_diff
832328216adc0a7e1f70a31d5ee48c9ab7f2152d83816122736cf42ac4b2ebd6 leafy_grass_nor_gl
0c2a1d91aacb8e54a496051b59854e51e456fe858abeade778e308359ef16463 leafy_grass_rough
a56281b644de614787340f3db45e28d2f72ec32fc19a442f99002bae0ab11398 brown_mud_dry_diff
4dd82ecb3e810d4de49d34c7d6cc30152129434a58b3bd786bc9952bc8874877 brown_mud_dry_nor_gl
31fb99629f533924b1150a7dac8d9432de85450bb45cda5033e3eb723f8dda04 brown_mud_dry_rough
bc1624594ce807f04eaa023f6f9df93ffefd20904570cd46ca302b954ef80eec gravelly_sand_diff
7ccb08525d46520a6d00262f4f73483b3569cc6cbc2908da069f033290d1c2f8 gravelly_sand_nor_gl
57188f62c17950f96a5f2b8ce11bc9776e2b5bff8eff5c903402d89553ba3654 gravelly_sand_rough
ea48e0e47ad42c8bd312476178b1248ec66f0eb19156a26a1c222f2a40caaf2d rock_face_03_diff
c6423169583f31715cf0636954bad524e806848a5f2861fcea6794275f726ff0 rock_face_03_nor_gl
9e3d9a2fd75244892e7acb6bab2eaed1279299510a7970672c0ee27ff1c19fea rock_face_03_rough
920fa0bed0c9d78c1d530e99795113afd532d7db746de440f4a85d7c83ed0f1a bark_brown_02_diff
0d5e691e8ad8bcd093a3587887fda2a6b4a948b5708a4f256f7919584c6eb857 bark_brown_02_nor_gl
68125592de36e15bae7aa6db85c4d135aeb7e5653199ba226483a70f6d69837d bark_brown_02_rough
89ddfbff0388d30caff902ba600cdf75eb1e651ca71ece6594b5a9b27abb47ab pine_bark_diff
666e5f175a010f12577687dd8029125bff99110e6a97958afb295b34266437db pine_bark_nor_gl
04f466447098d0b6d3d4abdc69ce5766d5da67eedfa076e4a3f22fe6996a60a8 pine_bark_rough
MAPS

# Poly Haven, CC0: the hand tools that are glTF models, with their 1k colour, normal and shade-roughness-metal maps
while read -r sha name path; do
    file=.deps/assets/tools/$name
    [ -f "$file" ] && continue
    tmp=$(mktemp -d)
    curl -fL -o "$tmp/asset" "https://dl.polyhaven.org/file/ph-assets/Models/$path"
    echo "$sha  $tmp/asset" | shasum -a 256 -c -
    mkdir -p .deps/assets/tools
    mv "$tmp/asset" "$file"
    rm -rf "$tmp"
done <<'TOOLS'
b162c83a8e35c869aef4f50e2cd80a750be248389e829f6cf9ced73ba094b9db drill.gltf gltf/1k/Drill_01/Drill_01_1k.gltf
2c1cfdc0d3e65ca490e0bd5cdc28173672bf68f9bb62278cc7094c9c5d6a7dcb drill_diff.jpg jpg/1k/Drill_01/Drill_01_diff_1k.jpg
974670d66a17cceebec08dcee5e4895684b519bcd2e4c8ea748a955fe1e41057 drill_arm.jpg jpg/1k/Drill_01/Drill_01_arm_1k.jpg
08d3efc87520243ad9ef031ec0d67369dac5aae2752f8db33988015cbb06e2eb drill_nor.jpg jpg/1k/Drill_01/Drill_01_nor_gl_1k.jpg
0353e743c05051546945fd2d79e9c96bfad7ad387e0d47bc5d408d78ae7b9fe8 drill.bin gltf/4k/Drill_01/Drill_01.bin
9a04c36b03f25550495c32e36522b603b23b30ad4eb5f55c1bb20cfc41d64444 wrench.gltf gltf/1k/combination_wrench/combination_wrench_1k.gltf
08bcbb3b7ff3690c55b5368341843b43b2e8f7a1276315f38e1d7ec37107d8dd wrench_nor.jpg jpg/1k/combination_wrench/combination_wrench_nor_gl_1k.jpg
5cbfc5a8603d95cd310e299042d7e7a458e287dd6ca74a53228ff70c22d96071 wrench_diff.jpg jpg/1k/combination_wrench/combination_wrench_diff_1k.jpg
ab406ce49461fa36e197ded4fa7950ab5947237f7f6c17ed289271b51e493403 wrench_arm.jpg jpg/1k/combination_wrench/combination_wrench_arm_1k.jpg
799674a7f462991b17badd71e32d51fe92b3f8d88156ad38663c1da8d441e8c3 wrench.bin gltf/4k/combination_wrench/combination_wrench.bin
bb1d8974df16b2d75a786b2e019a0382a38aacab9850efe94df40899c7d0bab3 crowbar.gltf gltf/1k/crowbar_01/crowbar_01_1k.gltf
09689be72e5dedb35ba6be5eaca4cc7865f5fb0899d9a91f856f040adec3a31e crowbar_nor.jpg jpg/1k/crowbar_01/crowbar_01_nor_gl_1k.jpg
e6a836987045f155b6856f739369081fd0aa93578282c57723318cc834a3d739 crowbar_arm.jpg jpg/1k/crowbar_01/crowbar_01_arm_1k.jpg
85e90d3ac56ace801b3036c806f9578aed78cce85724aa01b7c5b32e8606996d crowbar.bin gltf/8k/crowbar_01/crowbar_01.bin
940d6566a26806daf0e729cbe1a641a964d96a0bc073aba769973f757a92adb3 crowbar_diff.jpg jpg/1k/crowbar_01/crowbar_01_diff_1k.jpg
7f353c8ed3392e7bc63f30f9a80cb39b3667215e49b3969ab5ab7777e7916ee7 can.gltf gltf/1k/spray_paint_bottles_02/spray_paint_bottles_02_1k.gltf
5d9b97751a47fc77ff4144d0d99cd4d3451b63d92e4d671de6c4916821cab680 can_arm.jpg jpg/1k/spray_paint_bottles_02/spray_paint_bottles_02_arm_1k.jpg
fe8bdc651b631583192d3b8ead3e8e678785fce92f691fdf7a0564937a3f91be can_diff.jpg jpg/1k/spray_paint_bottles_02/spray_paint_bottles_02_diff_1k.jpg
2bd32796b447c96f2def7770835611caefee81c15e91cfebf497283690ed2a4a can.bin gltf/4k/spray_paint_bottles_02/spray_paint_bottles_02.bin
2f670c5a9819b366087708e46e38ae2e41739a0af1a73d8216f9280e3d9fb657 can_nor.jpg jpg/1k/spray_paint_bottles_02/spray_paint_bottles_02_nor_gl_1k.jpg
TOOLS

# W3C WebXR Input Profiles, MIT: sculpted 25-joint rigged VR hand meshes
while read -r sha side; do
    file=.deps/assets/hands/$side.glb
    [ -f "$file" ] && continue
    tmp=$(mktemp -d)
    curl -fL -o "$tmp/$side.glb" "https://cdn.jsdelivr.net/npm/@webxr-input-profiles/assets@latest/dist/profiles/generic-hand/$side.glb"
    echo "$sha  $tmp/$side.glb" | shasum -a 256 -c -
    mkdir -p .deps/assets/hands
    mv "$tmp/$side.glb" "$file"
    rm -rf "$tmp"
done <<'HANDS'
bc67783144944ea1cda54d9247885825ea5fb9d4651469fe7d00be517a5c2b87 left
291790c14f7f88a7f9bd35330c47392ed8e8d395ae6728f4bb7089f1bc1f2b96 right
HANDS

# OpenGameArt, CC0: the recorded sounds, as 48 kHz mono WAV
if [ ! -f .deps/assets/sounds/.done ]; then
    tmp=$(mktemp -d)
    mkdir -p .deps/assets/sounds
    while read -r sha name names; do
        curl -fL -o "$tmp/$name" "https://opengameart.org/sites/default/files/$name"
        echo "$sha  $tmp/$name" | shasum -a 256 -c -
        for sound in $names; do
            unzip -p "$tmp/$name" "$sound.ogg" > "$tmp/$sound.ogg"
            afconvert -f WAVE -d LEI16@48000 -c 1 "$tmp/$sound.ogg" ".deps/assets/sounds/$sound.wav"
        done
    done <<'SOUNDS'
a5c135878c132f1c59cca54e60061c296cd0ac27ad031ca2c41b8cd5cab3c706 100-CC0-SFX_0.zip switch_01
be6eba63b03409ac0c77787a956b1503a7c186403d04aef9725c52644a4b7878 100-CC0-wood-metal-SFX.zip metal_hit_01 metal_hit_02 metal_hit_03 metal_hit_04 metal_hit_05 wood_hit_01 wood_hit_02 wood_hit_03 wood_hit_04 wood_hit_05 wood_hit_06 metal_sheet_01 metal_sheet_02
987d072b7deaa65177e005ddd8185f2351be7c9a76cd7575dea560549c39b33b %5Bkdd%5DDifferentSteps_0.zip stone01 leaves01 leaves02 gravel mud02
0fc61b4494e2e893c0c015ced4877b3f689c7d84a48cb61daecd7ddb52db797b sfx_100_v2.zip sfx100v2_footstep_01 sfx100v2_footstep_02 sfx100v2_footstep_wet_01 sfx100v2_footstep_wet_02 sfx100v2_footstep_wood_01 sfx100v2_footstep_wood_02 sfx100v2_footstep_wood_03 sfx100v2_footstep_wood_04
e6ee04d91c5f4d30cfda1260d2c9d1faf96fda36319287215fbd07bcb1a80451 sfx_breaking_and_falling.zip bfh1_rock_hit_01 bfh1_rock_falling_01 bfh1_rock_falling_02 bfh1_glass_hit_01 bfh1_glass_hit_02 bfh1_hit_01 bfh1_hit_02 bfh1_hit_03 bfh1_hit_04 bfh1_metal_falling_01 bfh1_metal_falling_02 bfh1_wood_breaking_01 bfh1_wood_breaking_02 bfh1_wood_breaking_03 bfh1_rock_breaking_01 bfh1_rock_breaking_02 bfh1_glass_breaking_01 bfh1_glass_breaking_02
SOUNDS
    rm -rf "$tmp"
    touch .deps/assets/sounds/.done
fi

if [ ! -d .deps/oxrsys ]; then
    fetch .deps/oxrsys https://github.com/demonixis/oxrsys "$OXRSYS_COMMIT"
    git -C .deps/oxrsys apply "$PWD"/patches/oxrsys-*.patch
fi
# The runtime goes into the app, so it is a release build that does not name this folder.
paths="-ffile-prefix-map=$PWD/="
cmake -S .deps/oxrsys -B .deps/oxrsys/build -DCMAKE_BUILD_TYPE=Release -DCMAKE_CXX_FLAGS="$paths" \
    -DCMAKE_OBJCXX_FLAGS="$paths" -DOXRSYS_VULKAN_INCLUDE_DIR="$PWD/.deps/vulkan/macOS/include"
cmake --build .deps/oxrsys/build --parallel --target oxrsys_runtime openxr_loader
