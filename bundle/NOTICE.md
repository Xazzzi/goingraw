# Third-party software in Goingraw.app

| Part | Version | Licence | Text |
| --- | --- | --- | --- |
| OXRSys runtime and encoder helper, modified | 1.3.0, commit bacca67c767b6f0d06ab85eb6b3c7b942a719b5e | MPL-2.0 | OXRSys.txt |
| spdlog (in OXRSys) | 1.15.3 | MIT | spdlog.txt |
| {fmt} (in spdlog) | as shipped with spdlog 1.15.3 | MIT with exception | fmt.rst |
| GLM (in OXRSys) | 1.0.1 | MIT or Happy Bunny | GLM.txt |
| OpenXR loader and headers | 1.1.57 | Apache-2.0 or MIT | OpenXR-SDK.txt |
| JsonCpp (in the OpenXR loader) | as shipped with OpenXR-SDK 1.1.57 | Public domain or MIT | JsonCpp.txt |
| NVRHI | commit 648f745142a929a1a61c91799a3be1f6969bbcf8 | MIT | NVRHI.txt |
| Vulkan-Headers | Vulkan SDK 1.4.370.0 | Apache-2.0 or MIT | Vulkan-Headers.txt |
| Vulkan loader | Vulkan SDK 1.4.370.0, commit 664d675319b3b59671709f9af46563ac65a51e6b | Apache-2.0 | Vulkan-Loader.txt |
| cJSON (in the Vulkan loader) | as shipped with the Vulkan loader | MIT | cJSON.txt |
| KosmicKrisp (Mesa) | Vulkan SDK 1.4.370.0, commit adad2398e9916187715a8e79e698ad8d1da69eb6 | MIT, with the parts below | KosmicKrisp/license.rst, MIT.txt, copyrights.txt |
| C11 threads (in Mesa) | as shipped with KosmicKrisp | BSL-1.0 | KosmicKrisp/BSL-1.0.txt |
| Berkeley SoftFloat (in Mesa) | 3e, modified | BSD-3-Clause | KosmicKrisp/SoftFloat.txt |
| xxHash (in Mesa) | as shipped with KosmicKrisp | BSD-2-Clause | KosmicKrisp/xxHash.txt |
| BLAKE3 (in Mesa) | 1.8.2, modified | CC0-1.0 | KosmicKrisp/BLAKE3.txt |
| Jolt Physics | 5.7.0, commit cf16769bb0ede9c45d57d06068ff0689e9702f5c | MIT | JoltPhysics.txt |
| Zig standard library | 0.17.1 | MIT | Zig.txt |
| Ground material `leafy_grass` (colour, normal, roughness), [Poly Haven](https://polyhaven.com/a/leafy_grass) | 1k | CC0-1.0 | none required |
| Ground material `brown_mud_dry` (colour, normal, roughness), [Poly Haven](https://polyhaven.com/a/brown_mud_dry) | 1k | CC0-1.0 | none required |
| Ground material `gravelly_sand` (colour, normal, roughness), [Poly Haven](https://polyhaven.com/a/gravelly_sand) | 1k | CC0-1.0 | none required |
| Ground material `rock_face_03` (colour, normal, roughness), [Poly Haven](https://polyhaven.com/a/rock_face_03) | 1k | CC0-1.0 | none required |
| Bark material `bark_brown_02` (colour, normal, roughness), [Poly Haven](https://polyhaven.com/a/bark_brown_02) | 1k | CC0-1.0 | none required |
| Bark material `pine_bark` (colour, normal, roughness), [Poly Haven](https://polyhaven.com/a/pine_bark) | 1k | CC0-1.0 | none required |
| Tool model and textures `Drill_01` (drill), [Poly Haven](https://polyhaven.com/a/Drill_01) | glTF, 1k | CC0-1.0 | none required |
| Tool model and textures `combination_wrench` (wrench), [Poly Haven](https://polyhaven.com/a/combination_wrench) | glTF, 1k | CC0-1.0 | none required |
| Tool model and textures `crowbar_01` (crowbar), [Poly Haven](https://polyhaven.com/a/crowbar_01) | glTF, 1k | CC0-1.0 | none required |
| Tool model and textures `spray_paint_bottles_02` (spray can), [Poly Haven](https://polyhaven.com/a/spray_paint_bottles_02) | glTF, 1k | CC0-1.0 | none required |
| Hand models `generic-hand` (`left.glb`, `right.glb`), [@webxr-input-profiles/assets](https://github.com/immersive-web/webxr-input-profiles) | glTF/GLB | MIT | — |
| Sounds from [100 CC0 SFX](https://opengameart.org/content/100-cc0-sfx), OpenGameArt | WAV, 48 kHz mono | CC0-1.0 | none required |
| Sounds from [100 CC0 metal and wood SFX](https://opengameart.org/content/100-cc0-metal-and-wood-sfx), OpenGameArt | WAV, 48 kHz mono | CC0-1.0 | none required |
| Sounds from [Different steps](https://opengameart.org/content/different-steps-on-wood-stone-leaves-gravel-and-mud), OpenGameArt | WAV, 48 kHz mono | CC0-1.0 | none required |
| Sounds from [100 CC0 SFX #2](https://opengameart.org/content/100-cc0-sfx-2), OpenGameArt | WAV, 48 kHz mono | CC0-1.0 | none required |
| Sounds from [75 CC0 breaking, falling and hit SFX](https://opengameart.org/content/75-cc0-breaking-falling-hit-sfx), OpenGameArt | WAV, 48 kHz mono | CC0-1.0 | none required |

## Source of the modified OXRSys

The source is <https://github.com/demonixis/oxrsys> at commit bacca67c767b6f0d06ab85eb6b3c7b942a719b5e,
with the patches in `oxrsys-patches` applied in alphabetical order. Source and patches are under MPL-2.0.

## Where the Vulkan loader and KosmicKrisp texts come from

The Vulkan SDK leaves them out, so they are copied from the repositories at the commits above.

- <https://github.com/KhronosGroup/Vulkan-Loader>: `LICENSE.txt`, and `cJSON.txt` from the top of `loader/cJSON.c`.
- <https://github.com/LunarG/KosmicKrisp>: `docs/license.rst`, `licenses/MIT`, `licenses/BSL-1.0`, and the top of
  `src/util/softfloat.c` and `src/util/xxhash.h`. `copyrights.txt` lists the copyright lines found in `src/kosmickrisp`,
  `compiler`, `util`, `vulkan`, `c11` and `poly`, which includes some files that are not in the driver.
- <https://github.com/BLAKE3-team/BLAKE3>: `LICENSE_CC0` at tag 1.8.2, the version named in Mesa's `src/util/blake3/README`.
