# PaoBeauty Architecture (虚空光脸)

`PaoBeauty` is an MIT-licensed, Apple Silicon-native Final Cut Pro portrait retouching and face-sculpting plugin under the **虚空光脸** category, built on Apple's **FxPlug 4** out-of-process XPC architecture. It relies purely on macOS native frameworks (`FxPlug`, `PluginManager`, `Vision`, `Metal`, `CoreImage`, `CoreMedia`, `IOSurface`) with zero third-party AI model weights bundled.

## 1. Out-of-Process FxPlug 4 Bundle Layout

```text
/Applications/PaoBeauty.app/                      (Wrapper Application, com.cosmosfilm.paobeauty, APPL)
├── Contents/Info.plist
├── Contents/MacOS/PaoBeauty                      (Minimal programmatic AppKit host window)
└── Contents/PlugIns/PaoBeauty.pluginkit/         (XPC Service Extension, com.cosmosfilm.paobeauty.fxplug, XPC!)
    ├── Contents/Info.plist                       (PlugInKit + ProPlugPlugInList + XPCService)
    ├── Contents/MacOS/PaoBeauty                  (Calls [FxPrincipal startServicePrincipal])
    ├── Contents/Resources/PaoBeauty.metal        (Multi-pass Metal compute shaders compiled at runtime)
    └── Contents/Frameworks/
        ├── FxPlug.framework                      (Embedded at build time, never committed to Git)
        └── PluginManager.framework               (Embedded at build time, never committed to Git)
```

Motion Effect Template (clean XML, zero redundant Rig headers, no Apple Motion GUI required):

```text
$HOME/Movies/Motion Templates.localized/Effects.localized/虚空光脸/PaoBeauty/
├── PaoBeauty.moef                                (OZML 5.13 XML publishing exactly 25 controls)
├── Drop Zone.tiff                                (Copied from FCP built-in resources at build time)
├── large.png                                     (640x360 虚空光脸 · PaoBeauty thumbnail, uchg locked)
└── small.png                                     (192x108 虚空光脸 · PaoBeauty thumbnail, uchg locked)
```

## 2. Modular Pipeline Architecture

```text
PaoBeauty/
├── Core/
│   ├── PBParameters.h                # 3 groups, 25 parameter IDs (v4), stateRevision & fast-path helpers
│   ├── PBUpdateChecker.h/.m          # Shared GitHub Releases API checker & semver comparator
│   └── PBFaceTypes.h                 # Byte-identical C (simd) / MSL face landmark & 160-byte uniform structs
├── Vision/
│   ├── PBFaceAnalyzer.h              # Abstract analyzer protocol (decoupled for future local CoreML)
│   ├── PBOneEuroFilter.h/.m          # 1-Euro Filter keyed on CMTime (auto-resets on |dt| > 0.15s)
│   ├── PBFaceGeometry.h/.m           # Eye metrics, face axis, yaw/conf weight, 1D Laplacian contour
│   └── PBVisionFaceAnalyzer.h/.m     # VNDetectFaceLandmarksRequest (Rev 3, 76 pts) + on-demand VNGeneratePersonSegmentationRequest
├── Render/
│   └── PBMetalRenderer.h/.m          # Per-device pipeline cache, lazy textures & PBTextureMapping affine tile renderer
├── Shaders/
│   └── PaoBeauty.metal               # 4 compute kernels (passthrough, warp+masks, bilateral H/V, composite)
├── Plugin/
│   ├── main.m                        # FxPrincipal XPC service entry point
│   ├── PaoBeautyPlugIn.h/.m          # <FxTileableEffect> registration, pixelTransform/imageOrigin mapping & cache invalidation
│   └── Info.plist                    # Unique Bundle IDs, Group/Filter UUIDs & XPC metadata
├── WrapperApp/
│   ├── main.m                        # Native AppKit updater GUI (虚空光脸 · PaoBeauty 更新器)
│   ├── Info.plist
│   └── SandboxEntitlements.entitlements
├── Vendor/FxPlugSDK/                 # Clean-room FxPlug 4.3.6 ABI bridge headers
└── PaoBeauty.xcodeproj/              # Standard Xcode project (valid 24-char hex PBX IDs)
```

## 3. Multi-Pass Apple Silicon Metal Pipeline

1. **Fast Path (`pb_passthrough`)**: When all retouching/sculpting sliders are `0` and `debugView == 0`, Vision is skipped and pixels are sampled across the full destination tile with `PBTextureMapping` affine alignment.
2. **Coordinate & Tile Alignment (`PaoBeautyPlugIn.m` & `PBMetalRenderer.m`)**:
   - Computes `dst -> src` `PBTextureMapping` from `tilePixelBounds`, `FxMatrix44` `pixelTransform`, and `imageOrigin` (`TOP_LEFT` / `BOTTOM_LEFT`).
   - Correctly handles asymmetric Final Cut Pro tile padding (`dstTex != srcTex`) and 4K-in-1080p (`Spatial Conform = 无`) transforms without clipping or vertical shift, while keeping Vision landmarks, warp, masks, and half-res bilateral passes in source texture space.
   - Bumps `stateRevision` on `parameterChanged:atTime:error:` and resets temporal state so host resets refresh the viewer immediately.
3. **Pass 1 (`pb_warp_and_masks`, full-res)**:
   - Runs `VNDetectFaceLandmarksRequest` (Rev 3, 76 pts) and, only when face sculpting is active, on-demand `VNGeneratePersonSegmentationRequest` (`Fast`, `OneComponent8`) uploaded as `R8Unorm`.
   - Applies 14 face-sculpting fields (`流畅脸`, `小脸`, `瘦脸`, `窄脸`, `下颌线`, `下颌骨`, `颧骨`, `短脸`, `V脸`, `下巴长短`, `下庭`, `中庭`, `上庭`, `发际线`) plus `大眼` in eye-anchored anatomical coordinates with soft-knee saturation and `faceWeight` attenuation.
   - Locks background edges using a full-head oval C2-quintic SDF combined with a wide soft neural person-matte cap, controlled by `遮罩扩展` and `遮罩羽化` to prevent hair-wisp double-edge ghosting and distant background bending.
   - Evaluates 4-channel `maskTex` (`RGBA8Unorm`) at `srcUV` so masks stay locked pixel-for-pixel onto the warped face:
     - `R`: Skin mask (contour + forehead dome minus eyes/brows/lips/nostrils, YCbCr skin likelihood gated).
     - `G`: Tear-trough dark-circle crescent preserving 卧蚕, weighted toward the inner tear trough and skin-color gated.
     - `B`: Teeth mask (clipped inside `outerLips`, gated by luminance/Cr/saturation thresholds excluding dark oral cavity and red tongue/gums).
     - `A`: `warpBgProtect` active warp mask shared directly with Mode 3 debug view.
4. **Passes 2a & 2b (`pb_bilateral_h` & `pb_bilateral_v`, half-res)**:
   - Separable edge-preserving bilateral filter producing low-frequency skin layer `lowFreqTex`. Skipped automatically when only warp or Mode 1 debug is active.
5. **Pass 3 (`pb_beauty_composite`, full-res)**:
   - `磨皮`: high/low-frequency separation keeping natural pores & sharp structural edges, with localized red-spot evening.
   - `祛黑眼圈`: samples skin-weighted cheek reference points below each eye, lifts only darker shadow pixels while preserving 卧蚕, neutralizes tint, and keeps high-frequency skin texture.
   - `美白`: highlight-safe soft-shoulder luminance lift with subtle cool-ivory de-yellowing inside skin mask.
   - `白牙`: yellow saturation reduction + gentle luminance lift inside tooth-gated mask.
   - `调试视图`: Mode 0 normal; Mode 1 emerald raw contour + gold 1D smoothed contour + 76 landmarks + pupil crosshairs; Mode 2 live `maskTex` heatmap (amber=skin, cyan=dark circle crescent, magenta=teeth); Mode 3 `形变遮罩视图` (active warp mask overlay + 50% feather boundary + raw contour reference).

## 4. Clean Inspector Parameter Map (25 Direct Controls, Zero Extra Headers)

| Param ID | Group | Name | Type | Range | Default | `.moef` Channel |
|----------|-------|------|------|-------|---------|-----------------|
| 101 | 皮肤与气色 | 磨皮 | Float Slider | 0-100 | 0 | `./100/101` |
| 102 | 皮肤与气色 | 祛黑眼圈 | Float Slider | 0-100 | 0 | `./100/102` |
| 103 | 皮肤与气色 | 美白 | Float Slider | 0-100 | 0 | `./100/103` |
| 104 | 皮肤与气色 | 白牙 | Float Slider | 0-100 | 0 | `./100/104` |
| 201 | 脸型与五官 | 流畅脸 | Float Slider | 0-100 | 0 | `./200/201` |
| 207 | 脸型与五官 | 小脸 | Float Slider | 0-100 | 0 | `./200/207` |
| 202 | 脸型与五官 | 瘦脸 | Float Slider | 0-100 | 0 | `./200/202` |
| 208 | 脸型与五官 | 窄脸 | Float Slider | -50 to +50 | 0 | `./200/208` |
| 209 | 脸型与五官 | 下颌线 | Float Slider | 0-100 | 0 | `./200/209` |
| 210 | 脸型与五官 | 下颌骨 | Float Slider | 0-100 | 0 | `./200/210` |
| 211 | 脸型与五官 | 颧骨 | Float Slider | 0-100 | 0 | `./200/211` |
| 212 | 脸型与五官 | 短脸 | Float Slider | 0-100 | 0 | `./200/212` |
| 203 | 脸型与五官 | V脸 | Float Slider | 0-100 | 0 | `./200/203` |
| 213 | 脸型与五官 | 下巴长短 | Float Slider | -50 to +50 | 0 | `./200/213` |
| 214 | 脸型与五官 | 下庭 | Float Slider | -50 to +50 | 0 | `./200/214` |
| 215 | 脸型与五官 | 中庭 | Float Slider | -50 to +50 | 0 | `./200/215` |
| 216 | 脸型与五官 | 上庭 | Float Slider | -50 to +50 | 0 | `./200/216` |
| 217 | 脸型与五官 | 发际线 | Float Slider | -50 to +50 | 0 | `./200/217` |
| 204 | 脸型与五官 | 大眼 | Float Slider | 0-100 | 0 | `./200/204` |
| 205 | 脸型与五官 | 遮罩扩展 | Float Slider | -100 to +100 | 0 | `./200/205` |
| 206 | 脸型与五官 | 遮罩羽化 | Float Slider | 0-100 | 55 | `./200/206` |
| 301 | 稳定与调试 | 时域防抖平滑 | Checkbox | Bool | YES (1) | `./300/301` |
| 302 | 稳定与调试 | 调试视图 | Popup Menu | 0 / 1 / 2 / 3 | 0 | `./300/302` |
| 303 | 稳定与调试 | 插件版本 | Read-only String | - | current version | `./300/303` |
| 304 | 稳定与调试 | 检查 / 一键更新 | Push Button | - | - | `./300/304` |

`调试视图` entries:
- `0`: `正常画面`
- `1`: `特征点与流畅脸轮廓线`
- `2`: `皮肤+黑眼圈+白牙遮罩热力图`
- `3`: `形变遮罩视图`
