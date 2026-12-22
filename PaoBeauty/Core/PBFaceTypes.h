#ifndef PAOBEAUTY_FACE_TYPES_H
#define PAOBEAUTY_FACE_TYPES_H

#ifdef __METAL_VERSION__
#include <metal_stdlib>
typedef metal::float2 pb_float2;
typedef metal::float4 pb_float4;
#else
#include <stdint.h>
#include <simd/simd.h>
typedef simd_float2 pb_float2;
typedef simd_float4 pb_float4;
#endif

#define PB_MAX_ALL_POINTS    76
#define PB_MAX_CONTOUR       24
#define PB_MAX_EYEBROW       12
#define PB_MAX_EYE           12
#define PB_MAX_NOSE          16
#define PB_MAX_NOSE_CREST    12
#define PB_MAX_OUTER_LIPS    20
#define PB_MAX_INNER_LIPS    12

// All coordinates are in Metal texture UV space:
// origin (0, 0) at top-left, (1, 1) at bottom-right.
// Layout is identical byte-for-byte between Objective-C (simd) and MSL.
typedef struct PBFaceData {
    uint32_t hasFace;
    uint32_t hasPupils;
    float yawRadians;
    float rollRadians;

    float confidence;
    float faceWeight;
    uint32_t allPointCount;
    uint32_t contourCount;

    uint32_t leftEyebrowCount;
    uint32_t rightEyebrowCount;
    uint32_t leftEyeCount;
    uint32_t rightEyeCount;

    uint32_t noseCount;
    uint32_t noseCrestCount;
    uint32_t outerLipsCount;
    uint32_t innerLipsCount;

    pb_float4 boundingBoxUV;   // (minU, minV, maxU, maxV)
    pb_float2 leftPupil;
    pb_float2 rightPupil;
    pb_float2 leftEyeCenter;
    pb_float2 rightEyeCenter;

    float leftEyeWidth;
    float leftEyeHeight;
    float rightEyeWidth;
    float rightEyeHeight;

    pb_float2 faceCenter;
    pb_float2 faceAxisDown;    // Unit vector pointing brow midpoint -> chin

    float faceWidth;
    float faceHeight;
    float reserved0;
    float reserved1;

    pb_float2 allPoints[PB_MAX_ALL_POINTS];
    pb_float2 faceContour[PB_MAX_CONTOUR];
    pb_float2 smoothedContour[PB_MAX_CONTOUR]; // 1D constrained Laplacian target curve
    pb_float2 leftEyebrow[PB_MAX_EYEBROW];
    pb_float2 rightEyebrow[PB_MAX_EYEBROW];
    pb_float2 leftEye[PB_MAX_EYE];
    pb_float2 rightEye[PB_MAX_EYE];
    pb_float2 nose[PB_MAX_NOSE];
    pb_float2 noseCrest[PB_MAX_NOSE_CREST];
    pb_float2 outerLips[PB_MAX_OUTER_LIPS];
    pb_float2 innerLips[PB_MAX_INNER_LIPS];
} PBFaceData;

typedef struct PBMetalUniforms {
    uint32_t width;
    uint32_t height;
    uint32_t debugView;
    uint32_t hasFace;

    // Skin & tone normalized strengths in [0.0, 1.0]
    float skinSmooth;
    float darkCircle;
    float whitening;
    float teethWhiten;

    // Face sculpting (unidirectional [0.0, 1.0], bidirectional [-1.0, +1.0])
    float smoothContour;
    float smallFace;
    float slimFace;
    float narrowFace;

    float jawline;
    float jawbone;
    float cheekbone;
    float shortFace;

    float vFace;
    float chinLength;
    float lowerCourt;
    float midCourt;

    float upperCourt;
    float hairline;
    float bigEye;
    float maskExpand;   // [-1.0, +1.0], default 0.0

    float maskFeather;  // [0.0, 1.0], default 0.55
    float aspectRatio;  // src width / src height
    float faceWeight;   // yaw & confidence attenuation [0.0, 1.0]
    uint32_t hasPersonMask;

    uint32_t dstWidth;
    uint32_t dstHeight;
    uint32_t reservedU0;
    uint32_t reservedU1;

    pb_float2 dstOriginUV; // source UV at dst pixel corner (0, 0)
    pb_float2 dstStepU;    // d(srcUV) per +1 dst pixel in X
    pb_float2 dstStepV;    // d(srcUV) per +1 dst pixel in Y
    pb_float2 reservedF2;
} PBMetalUniforms;

#endif /* PAOBEAUTY_FACE_TYPES_H */
