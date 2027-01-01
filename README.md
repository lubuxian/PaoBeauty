# PaoBeauty（虚空光脸）

MIT 开源、基于 Apple **FxPlug 4** 架构打造的 Apple Silicon 原生 Final Cut Pro 人像磨皮与脸型精修插件。

完全依赖 macOS 原生系统框架（`FxPlug`、`PluginManager`、`Vision`、`Metal`、`CoreImage`、`CoreMedia`、`IOSurface`），不内置任何第三方 AI 模型权重，无需联网、无需账号或激活码。

## 核心功能

### 皮肤与气色（4 项）
- **磨皮**：人脸尺度自适应高低频分离双边滤波，响应曲线顺滑（50 左右自然可用、100 细腻奶油肌），保留镜框/睫毛/发丝锐度并兼顾局部毛孔与红斑均匀化。
- **祛黑眼圈**：宽幅高斯与 C2 五次平滑超柔月牙遮罩，避开卧蚕区域，采用镜片内局部邻域与脸颊融合参考、保饱和度软封顶 Dodge & Burn 提亮，消除硬边与镜框光晕。
- **美白**：高光保护软肩提亮，皮肤遮罩内轻微去黄通透。
- **白牙**：外唇轮廓内结合亮度、色度与饱和度门控，仅中和多余黄调并做中性高光保护提亮（避免拉满发蓝发紫），同时保护舌头、牙龈与暗部口腔。

### 脸型与五官（15 项）
- **轮廓与脸型**：`流畅脸`（Taubin 无收缩轮廓平滑，100 强力下依然克制不塌陷）、`小脸`、`瘦脸`、`窄脸`、`下颌线`、`下颌骨`、`颧骨`、`短脸`、`V脸`
- **三庭五眼比例**：`下巴长短`、`下庭`、`中庭`、`上庭`、`发际线`（正值收短/收窄/下压发际线，负值拉长/放宽/上移发际线）
- **眼部精修**：`大眼`（径向温和放大，保护鼻梁与眼镜框）

### 背景防拉扯与发丝保护（2 项）
- `遮罩扩展`（`-100` 至 `+100`）与 `遮罩羽化`（`0` 至 `100`，默认 `55`）。
- 仅在启用脸型形变时按需调用 Apple Vision 人物分割（`VNGeneratePersonSegmentationRequest`），结合全头椭圆 C2 五次平滑距离场锁定背景直线，避免发丝边缘重影与拉扯。

### 稳定与调试及在线更新（4 项）
- **时域防抖平滑**：基于 `CMTime` 的 One-Euro Filter，切镜或大幅位移时自动重置并重新播种状态。
- **调试视图**（4 模式）：`正常画面`、`特征点与流畅脸轮廓线`、`皮肤+黑眼圈+白牙遮罩热力图`、`形变遮罩视图`。
- **内置一键更新**：插件检查器内直接显示当前版本状态与 **检查 / 一键更新** 按钮，点击后唤起 `/Applications/PaoBeauty.app` 自动查询 GitHub Releases、下载最新源码包、流式显示编译安装进度，并支持更新完成后一键重启 Final Cut Pro。

### Final Cut Pro 工程级兼容
- 完整支持 `RGBA16Float`、4K-in-1080p（`空间符合 = 无`）、`pixelTransform` 缩放、非对称 Tile 边距以及 `TOP_LEFT` / `BOTTOM_LEFT` 原点对齐。
- 实现 `parameterChanged:atTime:error:` 缓存版本递增，点击“还原参数”时画面即时刷新。
- 全部参数均为 0 且调试视图关闭时自动走 GPU 直通快路径，跳过 Vision 推理。

## 环境要求

- **硬件**：Apple Silicon Mac（M 系列芯片）
- **系统**：macOS 13.0 及以上
- **宿主**：已安装 Final Cut Pro（已在 Final Cut Pro 13.0.1 上实测验证，无需安装 Apple Motion）
- **编译工具**：Xcode Command Line Tools（终端执行 `xcode-select --install` 即可，无需完整 Xcode；若本机已安装 Xcode 和官方 FxPlug SDK，构建脚本会自动使用 `xcodebuild`）

## 快速安装（源码一键编译）

```bash
git clone https://github.com/lubuxian/PaoBeauty.git
cd PaoBeauty
bash scripts/build_and_install.sh
```

脚本会自动完成以下步骤：
1. 从本机 Final Cut Pro（或 `/Library/Developer/Frameworks`）复制运行时所需的 `FxPlug.framework` 与 `PluginManager.framework`。
2. 编译 `arm64` 版 `PaoBeauty.app` 与 XPC 扩展 `PaoBeauty.pluginkit`。
3. 由内而外完成签名（自动优先使用本机 `Apple Development` 证书，否则使用 ad-hoc `-` 签名）。
4. 安装至 `/Applications/PaoBeauty.app` 并通过 `pluginkit` 完成注册。
5. 生成并校验 `.moef` 模板，安装至 `$HOME/Movies/Motion Templates.localized/Effects.localized/虚空光脸/PaoBeauty/` 并锁定缩略图。
6. 编译并运行 `tests/paobeauty_tests.m` 全部 60 项算法、渲染与更新器单元测试。

安装完成后，请完全退出并重启 Final Cut Pro（`Command + Q`），即可在 **效果 → 虚空光脸 → PaoBeauty** 中找到插件。

## 一键更新

1. 在 Final Cut Pro 的 **PaoBeauty → 稳定与调试** 分组中查看 `插件版本` 状态，点击 **`检查 / 一键更新`** 按钮（或直接打开 `/Applications/PaoBeauty.app`）。
2. 更新器会自动连接 GitHub Releases API 检测新版本并展示更新说明。
3. 点击 **`一键更新`** 即可自动下载最新源码包并在本地完成编译、签名、注册与模板刷新（无新版本时按钮显示为 **`重新安装当前版本`**，方便随时修复环境）。
4. 更新完成后点击 **`重启 Final Cut Pro`** 即可立即加载新版插件。

## 参数一览

| 参数 ID | 分组 | 参数名称 | 控件类型 | 取值范围 | 默认值 | 说明 |
|---------|------|----------|----------|----------|--------|------|
| 101 | 皮肤与气色 | 磨皮 | 滑块 | 0 至 100 | 0 | 高低频分离磨皮与局部匀肤 |
| 102 | 皮肤与气色 | 祛黑眼圈 | 滑块 | 0 至 100 | 0 | 保留卧蚕的眼下暗沉提亮与色偏中和 |
| 103 | 皮肤与气色 | 美白 | 滑块 | 0 至 100 | 0 | 高光保护肤色提亮与轻度去黄 |
| 104 | 皮肤与气色 | 白牙 | 滑块 | 0 至 100 | 0 | 牙齿区域去黄提亮 |
| 201 | 脸型与五官 | 流畅脸 | 滑块 | 0 至 100 | 0 | Taubin 无收缩轮廓顺滑（克制不塌陷） |
| 207 | 脸型与五官 | 小脸 | 滑块 | 0 至 100 | 0 | 整体面部紧凑微缩 |
| 202 | 脸型与五官 | 瘦脸 | 滑块 | 0 至 100 | 0 | 中下颊宽半径内收与轻度提拉 |
| 208 | 脸型与五官 | 窄脸 | 滑块 | -50 至 +50 | 0 | 横向脸宽微调（正窄负宽） |
| 209 | 脸型与五官 | 下颌线 | 滑块 | 0 至 100 | 0 | 下颌边缘内收紧致 |
| 210 | 脸型与五官 | 下颌骨 | 滑块 | 0 至 100 | 0 | 下颌角位置柔和内收 |
| 211 | 脸型与五官 | 颧骨 | 滑块 | 0 至 100 | 0 | 颧骨外扩区域柔和内收 |
| 212 | 脸型与五官 | 短脸 | 滑块 | 0 至 100 | 0 | 纵向比例适度缩短 |
| 203 | 脸型与五官 | V脸 | 滑块 | 0 至 100 | 0 | 下颌斜向收窄提拉 |
| 213 | 脸型与五官 | 下巴长短 | 滑块 | -50 至 +50 | 0 | 下巴纵向微调（正短负长） |
| 214 | 脸型与五官 | 下庭 | 滑块 | -50 至 +50 | 0 | 下庭比例调节（正短负长） |
| 215 | 脸型与五官 | 中庭 | 滑块 | -50 至 +50 | 0 | 中庭比例调节（正短负长） |
| 216 | 脸型与五官 | 上庭 | 滑块 | -50 至 +50 | 0 | 上庭比例调节（正短负长） |
| 217 | 脸型与五官 | 发际线 | 滑块 | -50 至 +50 | 0 | 发际线高低调节（正低负高） |
| 204 | 脸型与五官 | 大眼 | 滑块 | 0 至 100 | 0 | 眼部自然径向放大 |
| 205 | 脸型与五官 | 遮罩扩展 | 滑块 | -100 至 +100 | 0 | 形变保护遮罩收缩或扩展 |
| 206 | 脸型与五官 | 遮罩羽化 | 滑块 | 0 至 100 | 55 | 形变边缘过渡羽化宽度 |
| 301 | 稳定与调试 | 时域防抖平滑 | 复选框 | 开/关 | 开 | One-Euro Filter 特征点防抖 |
| 302 | 稳定与调试 | 调试视图 | 下拉菜单 | 0 / 1 / 2 / 3 | 0 | 0 正常 / 1 特征点 / 2 遮罩热力图 / 3 形变遮罩 |
| 303 | 稳定与调试 | 插件版本 | 只读文本 | - | 当前版本 | 显示当前版本与最新检测状态 |
| 304 | 稳定与调试 | 检查 / 一键更新 | 按钮 | - | - | 唤起更新器检查并一键更新至 GitHub 最新版 |

## 卸载方法

先完全退出 Final Cut Pro，再执行以下命令：

```bash
pluginkit -r "/Applications/PaoBeauty.app/Contents/PlugIns/PaoBeauty.pluginkit" || true
rm -rf "/Applications/PaoBeauty.app"
TEMPLATE_DIR="$HOME/Movies/Motion Templates.localized/Effects.localized/虚空光脸/PaoBeauty"
chflags nouchg "$TEMPLATE_DIR/large.png" "$TEMPLATE_DIR/small.png" 2>/dev/null || true
rm -rf "$TEMPLATE_DIR"
```

## 架构说明与开源许可

- 详细架构与管线说明请参阅 [ARCHITECTURE.md](ARCHITECTURE.md)。
- 本项目采用 [MIT License](LICENSE) 开源许可。
- **第三方资源说明**：本仓库不包含 Apple 专有的 `FxPlug.framework`、`PluginManager.framework` 及 `Drop Zone.tiff` 占位资源，这些文件均在运行 `scripts/build_and_install.sh` 时从使用者本机已安装的 Final Cut Pro 中按需复制，仅用于本地构建与运行。
