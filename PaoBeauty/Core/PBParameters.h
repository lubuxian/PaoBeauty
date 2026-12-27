#ifndef PAOBEAUTY_PARAMETERS_H
#define PAOBEAUTY_PARAMETERS_H

#include <math.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Parameter group IDs
enum {
    PBGroupSkinAndTone = 100,   // 皮肤与气色
    PBGroupFaceShape   = 200,   // 脸型与五官
    PBGroupStability   = 300    // 稳定与调试
};

// Parameter IDs (must match scripts/generate_moef.py channel paths)
enum {
    // 皮肤与气色
    PBParamSkinSmooth  = 101,   // 磨皮 (0 - 100, default 0)
    PBParamDarkCircle  = 102,   // 祛黑眼圈 (0 - 100, default 0)
    PBParamWhitening   = 103,   // 美白 (0 - 100, default 0)
    PBParamTeethWhiten = 104,   // 白牙 (0 - 100, default 0)

    // 脸型与五官（对齐剪映脸型顺序与正负范围）
    PBParamSmoothContour = 201, // 流畅脸 (0 - 100, default 0)
    PBParamSmallFace     = 207, // 小脸 (0 - 100, default 0)
    PBParamSlimFace      = 202, // 瘦脸 (0 - 100, default 0)
    PBParamNarrowFace    = 208, // 窄脸 (-50 - +50, default 0)
    PBParamJawline       = 209, // 下颌线 (0 - 100, default 0)
    PBParamJawbone       = 210, // 下颌骨 (0 - 100, default 0)
    PBParamCheekbone     = 211, // 颧骨 (0 - 100, default 0)
    PBParamShortFace     = 212, // 短脸 (0 - 100, default 0)
    PBParamVFace         = 203, // V脸 (0 - 100, default 0)
    PBParamChinLength    = 213, // 下巴长短 (-50 - +50, default 0)
    PBParamLowerCourt    = 214, // 下庭 (-50 - +50, default 0)
    PBParamMidCourt      = 215, // 中庭 (-50 - +50, default 0)
    PBParamUpperCourt    = 216, // 上庭 (-50 - +50, default 0)
    PBParamHairline      = 217, // 发际线 (-50 - +50, default 0)
    PBParamBigEye        = 204, // 大眼 (0 - 100, default 0)
    PBParamMaskExpand    = 205, // 遮罩扩展 (-100 - +100, default 0)
    PBParamMaskFeather   = 206, // 遮罩羽化 (0 - 100, default 55)

    // 稳定与调试
    PBParamTemporalStabilize = 301, // 时域防抖平滑 (Bool, default YES)
    PBParamDebugView         = 302, // 调试视图 (Popup, default 0)
    PBParamUpdateStatus      = 303, // 插件版本状态 (Read-only String)
    PBParamCheckUpdate       = 304  // 检查 / 一键更新 (Push Button)
};

typedef enum PBDebugViewMode {
    PBDebugViewNormal      = 0, // 正常画面
    PBDebugViewLandmarks   = 1, // 特征点与流畅脸轮廓线
    PBDebugViewMaskHeatmap = 2, // 皮肤+黑眼圈+白牙遮罩热力图
    PBDebugViewWarpMask    = 3  // 形变遮罩视图
} PBDebugViewMode;

#define PB_PARAMS_VERSION 4u

typedef struct PBBeautyParams {
    uint32_t version;
    uint32_t stateRevision; // Incremented on host parameterChanged: so reset/edits always bypass stale cache

    // 皮肤与气色 (0.0 - 100.0)
    float skinSmooth;
    float darkCircle;
    float whitening;
    float teethWhiten;

    // 脸型与五官
    float smoothContour; // 0.0 - 100.0
    float smallFace;     // 0.0 - 100.0
    float slimFace;      // 0.0 - 100.0
    float narrowFace;    // -50.0 - +50.0 (+ narrower, - wider)
    float jawline;       // 0.0 - 100.0
    float jawbone;       // 0.0 - 100.0
    float cheekbone;     // 0.0 - 100.0
    float shortFace;     // 0.0 - 100.0
    float vFace;         // 0.0 - 100.0
    float chinLength;    // -50.0 - +50.0 (+ shorter, - longer)
    float lowerCourt;    // -50.0 - +50.0 (+ shorter, - longer)
    float midCourt;      // -50.0 - +50.0 (+ shorter, - longer)
    float upperCourt;    // -50.0 - +50.0 (+ shorter, - longer)
    float hairline;      // -50.0 - +50.0 (+ lower, - higher)
    float bigEye;        // 0.0 - 100.0

    // 形变遮罩控制
    float maskExpand;   // -100.0 (收缩) to +100.0 (扩展), default 0.0
    float maskFeather;  // 0.0 to 100.0, default 55.0

    // 稳定与调试
    uint32_t temporalStabilize; // 0 or 1
    uint32_t debugView;         // PBDebugViewMode
} PBBeautyParams;

static inline PBBeautyParams PBBeautyParamsDefault(void) {
    PBBeautyParams p;
    p.version = PB_PARAMS_VERSION;
    p.stateRevision = 0u;
    p.skinSmooth = 0.0f;
    p.darkCircle = 0.0f;
    p.whitening = 0.0f;
    p.teethWhiten = 0.0f;
    p.smoothContour = 0.0f;
    p.smallFace = 0.0f;
    p.slimFace = 0.0f;
    p.narrowFace = 0.0f;
    p.jawline = 0.0f;
    p.jawbone = 0.0f;
    p.cheekbone = 0.0f;
    p.shortFace = 0.0f;
    p.vFace = 0.0f;
    p.chinLength = 0.0f;
    p.lowerCourt = 0.0f;
    p.midCourt = 0.0f;
    p.upperCourt = 0.0f;
    p.hairline = 0.0f;
    p.bigEye = 0.0f;
    p.maskExpand = 0.0f;
    p.maskFeather = 55.0f;
    p.temporalStabilize = 1u;
    p.debugView = (uint32_t)PBDebugViewNormal;
    return p;
}

static inline int PBBeautyParamsNeedsProcessing(PBBeautyParams p) {
    return (p.skinSmooth > 0.001f ||
            p.darkCircle > 0.001f ||
            p.whitening > 0.001f ||
            p.teethWhiten > 0.001f ||
            p.smoothContour > 0.001f ||
            p.smallFace > 0.001f ||
            p.slimFace > 0.001f ||
            fabsf(p.narrowFace) > 0.001f ||
            p.jawline > 0.001f ||
            p.jawbone > 0.001f ||
            p.cheekbone > 0.001f ||
            p.shortFace > 0.001f ||
            p.vFace > 0.001f ||
            fabsf(p.chinLength) > 0.001f ||
            fabsf(p.lowerCourt) > 0.001f ||
            fabsf(p.midCourt) > 0.001f ||
            fabsf(p.upperCourt) > 0.001f ||
            fabsf(p.hairline) > 0.001f ||
            p.bigEye > 0.001f ||
            p.debugView != (uint32_t)PBDebugViewNormal) ? 1 : 0;
}

static inline int PBBeautyParamsNeedsWarp(PBBeautyParams p) {
    return (p.smoothContour > 0.001f ||
            p.smallFace > 0.001f ||
            p.slimFace > 0.001f ||
            fabsf(p.narrowFace) > 0.001f ||
            p.jawline > 0.001f ||
            p.jawbone > 0.001f ||
            p.cheekbone > 0.001f ||
            p.shortFace > 0.001f ||
            p.vFace > 0.001f ||
            fabsf(p.chinLength) > 0.001f ||
            fabsf(p.lowerCourt) > 0.001f ||
            fabsf(p.midCourt) > 0.001f ||
            fabsf(p.upperCourt) > 0.001f ||
            fabsf(p.hairline) > 0.001f ||
            p.debugView == (uint32_t)PBDebugViewWarpMask) ? 1 : 0;
}

static inline int PBBeautyParamsNeedsSkinPass(PBBeautyParams p) {
    return (p.skinSmooth > 0.001f ||
            p.darkCircle > 0.001f ||
            p.whitening > 0.001f ||
            p.teethWhiten > 0.001f ||
            p.debugView == (uint32_t)PBDebugViewMaskHeatmap) ? 1 : 0;
}

#ifdef __cplusplus
}
#endif

#endif /* PAOBEAUTY_PARAMETERS_H */
