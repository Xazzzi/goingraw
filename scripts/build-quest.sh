#!/bin/sh
# Builds the headset app from the patched OXRSys: build-quest.sh [oxrsys source] [output apk].
# Downloads 1.6 GB of Android tools into .deps/android; running it accepts the Android SDK licence.
set -eu
cd "$(dirname "$0")/.."

JDK_VERSION=17.0.21.1+2
JDK_SHA256=2a88ccb044a8fb00957be93245da6357c11b55717511509d147cbcc5d93b2109
NINJA_VERSION=1.13.2
NINJA_SHA256=c99048673aa765960a99cf10c6ddb9f1fad506099ff0a0e137ad8960a88f321b
GRADLE_VERSION=9.4.0
GRADLE_SHA256=60ea723356d81263e8002fec0fcf9e2b0eee0c0850c7a3d7ab0a63f2ccc601f3
PLATFORM_SHA1=0bb560a90a7a2cbd0dd8348224d518b638fe7949
BUILD_TOOLS_VERSION=36.0.0
BUILD_TOOLS_SHA1=199ae0047ee61e842f8ee0c6d3918e44fb9a1f83
NDK_VERSION=28.2.13676358
NDK_SHA1=fc20a6bf15a30fb3428c9b60a7308793a362dc6d

root=$PWD
source=$(cd "${1:-.deps/oxrsys}" && pwd)
apk=${2:-out/goingraw-quest.apk}
android=$root/.deps/android
export JAVA_HOME="$android/jdk-$JDK_VERSION/Contents/Home" ANDROID_HOME="$android/sdk"
export ANDROID_USER_HOME="$android/user" GRADLE_USER_HOME="$android/gradle"
mkdir -p "$ANDROID_HOME" "$ANDROID_USER_HOME" "$GRADLE_USER_HOME" "$(dirname "$apk")"
tmp=$(mktemp -d "$android/download.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

fetch() {
    curl -fsSL -o "$tmp/$1" "$2"
    echo "$4  $tmp/$1" | shasum -a "$3" -c -
}

if [ ! -d "$JAVA_HOME" ]; then
    fetch jdk.tar.gz "https://github.com/adoptium/temurin17-binaries/releases/download/jdk-17.0.21.1%2B2/OpenJDK17U-jdk_aarch64_mac_hotspot_17.0.21.1_2.tar.gz" 256 "$JDK_SHA256"
    tar -xzf "$tmp/jdk.tar.gz" -C "$android"
fi
if [ ! -d "$android/gradle-$GRADLE_VERSION" ]; then
    fetch gradle.zip "https://services.gradle.org/distributions/gradle-$GRADLE_VERSION-bin.zip" 256 "$GRADLE_SHA256"
    unzip -q "$tmp/gradle.zip" -d "$android"
fi
if [ ! -x "$android/ninja/ninja" ]; then
    fetch ninja.zip "https://github.com/ninja-build/ninja/releases/download/v$NINJA_VERSION/ninja-mac.zip" 256 "$NINJA_SHA256"
    unzip -q "$tmp/ninja.zip" -d "$android/ninja"
fi
sdk_package() {
    [ -d "$ANDROID_HOME/$1" ] && return
    fetch package.zip "https://dl.google.com/android/repository/$2" 1 "$3"
    unzip -q "$tmp/package.zip" -d "$tmp/package"
    mkdir -p "$(dirname "$ANDROID_HOME/$1")"
    mv "$tmp"/package/* "$ANDROID_HOME/$1"
    rm -r "$tmp/package" "$tmp/package.zip"
}
sdk_package platforms/android-35 platform-35_r02.zip "$PLATFORM_SHA1"
sdk_package "build-tools/$BUILD_TOOLS_VERSION" build-tools_r36_macosx.zip "$BUILD_TOOLS_SHA1"
sdk_package "ndk/$NDK_VERSION" android-ndk-r28c-darwin.zip "$NDK_SHA1"

# The SDK's own CMake is Intel only, so the installed one is used.
cmake=$(command -v cmake)
printf 'sdk.dir=%s\ncmake.dir=%s\n' "$ANDROID_HOME" "$(dirname "$(dirname "$cmake")")" \
    > "$source/clients/android-vr/local.properties"

cd "$source/clients/android-vr"
PATH="$android/ninja:$PATH" "$android/gradle-$GRADLE_VERSION/bin/gradle" --no-daemon --console=plain assembleRelease \
    -Pandroid.builder.sdkDownload=false -PoxrsysAndroidDisplayRefreshRateHz=90
cd "$root"
cp "$source/clients/android-vr/app/build/outputs/apk/release/app-release.apk" "$apk"
"$ANDROID_HOME/build-tools/$BUILD_TOOLS_VERSION/apksigner" verify "$apk"
echo "built $apk"
