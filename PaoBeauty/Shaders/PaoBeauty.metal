#include <metal_stdlib>
using namespace metal;

// Must match PaoBeauty/Core/PBFaceTypes.h byte-for-byte.
#define PB_MAX_ALL_POINTS    76
#define PB_MAX_CONTOUR       24
#define PB_MAX_EYEBROW       12
#define PB_MAX_EYE           12
#define PB_MAX_NOSE          16
#define PB_MAX_NOSE_CREST    12
#define PB_MAX_OUTER_LIPS    20
#define PB_MAX_INNER_LIPS    12

struct PBFaceData {
    uint hasFace;
    uint hasPupils;
    float yawRadians;
    float rollRadians;

    float confidence;
    float faceWeight;
    uint allPointCount;
    uint contourCount;

    uint leftEyebrowCount;
    uint rightEyebrowCount;
    uint leftEyeCount;
    uint rightEyeCount;

    uint noseCount;
    uint noseCrestCount;
    uint outerLipsCount;
    uint innerLipsCount;

    float4 boundingBoxUV;   // (minU, minV, maxU, maxV)
    float2 leftPupil;
    float2 rightPupil;
    float2 leftEyeCenter;
    float2 rightEyeCenter;

    float leftEyeWidth;
    float leftEyeHeight;
    float rightEyeWidth;
    float rightEyeHeight;

    float2 faceCenter;
    float2 faceAxisDown;

    float faceWidth;
    float faceHeight;
    float reserved0;
    float reserved1;

    float2 allPoints[PB_MAX_ALL_POINTS];
    float2 faceContour[PB_MAX_CONTOUR];
    float2 smoothedContour[PB_MAX_CONTOUR];
    float2 leftEyebrow[PB_MAX_EYEBROW];
    float2 rightEyebrow[PB_MAX_EYEBROW];
    float2 leftEye[PB_MAX_EYE];
    float2 rightEye[PB_MAX_EYE];
    float2 nose[PB_MAX_NOSE];
    float2 noseCrest[PB_MAX_NOSE_CREST];
    float2 outerLips[PB_MAX_OUTER_LIPS];
    float2 innerLips[PB_MAX_INNER_LIPS];
};

struct PBMetalUniforms {
    uint width;
    uint height;
    uint debugView;
    uint hasFace;

    float skinSmooth;
    float darkCircle;
    float whitening;
    float teethWhiten;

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
    float maskExpand;

    float maskFeather;
    float aspectRatio;
    float faceWeight;
    uint hasPersonMask;

    uint dstWidth;
    uint dstHeight;
    uint reservedU0;
    uint reservedU1;

    float2 dstOriginUV;
    float2 dstStepU;
    float2 dstStepV;
    float2 reservedF2;
};

static inline float pbQuinticStep(float edge0, float edge1, float x) {
    float t = clamp((x - edge0) / max(edge1 - edge0, 1e-5f), 0.0f, 1.0f);
    return t * t * t * (t * (t * 6.0f - 15.0f) + 10.0f);
}

constexpr sampler kPBLinearSampler(coord::normalized,
                                   address::clamp_to_edge,
                                   filter::linear);

static inline float pbLuma(float3 rgb) {
    return dot(rgb, float3(0.299f, 0.587f, 0.114f));
}

static inline float3 pbRGBToYCbCr(float3 rgb) {
    float3 c = clamp(rgb, 0.0f, 1.0f);
    float y  = dot(c, float3(0.299f, 0.587f, 0.114f));
    float cb = (c.b - y) * 0.564f + 0.5f;
    float cr = (c.r - y) * 0.713f + 0.5f;
    return float3(y, cb, cr);
}

// Smooth inclusive YCbCr skin-color likelihood gate.
// Rejects hair, dark eyeglass rims, background walls while keeping varied skin tones.
static inline float pbSkinLikelihood(float3 rgb) {
    float3 ycc = pbRGBToYCbCr(rgb);
    float y = ycc.x;
    float cb = ycc.y;
    float cr = ycc.z;

    float lumaGate = smoothstep(0.05f, 0.16f, y) * (1.0f - smoothstep(0.95f, 1.02f, y));
    float dx = (cb - 0.435f) / 0.130f;
    float dy = (cr - 0.568f) / 0.130f;
    float chromaGauss = exp(-(dx * dx + dy * dy));
    return clamp(lumaGate * smoothstep(0.05f, 0.40f, chromaGauss), 0.0f, 1.0f);
}

// HSV + YCbCr tooth-color gate: excludes dark oral shadows and red/pink tongue & gums.
static inline float pbToothColorGate(float3 rgb) {
    float3 c = clamp(rgb, 0.0f, 1.0f);
    float3 ycc = pbRGBToYCbCr(c);
    float y  = ycc.x;
    float cr = ycc.z;

    float maxC = max(c.r, max(c.g, c.b));
    float minC = min(c.r, min(c.g, c.b));
    float sat = (maxC > 1e-4f) ? ((maxC - minC) / maxC) : 0.0f;

    // Exclude dark oral cavity cleanly while keeping shadowed lower teeth
    float brightGate = smoothstep(0.23f, 0.36f, y);
    // Exclude high red/magenta chroma (tongue & gums) while keeping warm/ivory teeth
    float notRedCr = 1.0f - smoothstep(0.558f, 0.592f, cr);
    float redExcess = c.r - max(c.g, c.b);
    float notRedRGB = 1.0f - smoothstep(0.11f, 0.20f, redExcess);
    // Teeth can be ivory/yellowish-white, not heavily saturated
    float lowSat = 1.0f - smoothstep(0.30f, 0.46f, sat);

    return clamp(brightGate * notRedCr * notRedRGB * lowSat, 0.0f, 1.0f);
}

static inline float pbDistToSegment(float2 p, float2 a, float2 b) {
    float2 pa = p - a;
    float2 ba = b - a;
    float denom = max(dot(ba, ba), 1e-8f);
    float h = clamp(dot(pa, ba) / denom, 0.0f, 1.0f);
    return length(pa - ba * h);
}

// Signed distance to a closed polygon in UV space (negative inside, positive outside).
static float pbPolygonSignedDistance(float2 p, constant float2 *pts, uint count) {
    if (count < 3) {
        return 1.0f;
    }
    float minDist = 1e9f;
    bool inside = false;
    for (uint i = 0, j = count - 1; i < count; j = i++) {
        float2 a = pts[j];
        float2 b = pts[i];
        minDist = min(minDist, pbDistToSegment(p, a, b));
        bool cond = ((a.y > p.y) != (b.y > p.y)) &&
                    (p.x < (b.x - a.x) * (p.y - a.y) / ((b.y - a.y) + 1e-7f) + a.x);
        if (cond) {
            inside = !inside;
        }
    }
    return inside ? -minDist : minDist;
}

static float pbComputeEyeCutout(float2 p,
                                float2 aspectScale,
                                constant float2 *pts,
                                uint count,
                                float eyeWidth,
                                float eyeHeight) {
    if (count < 3) return 0.0f;
    float sd = pbPolygonSignedDistance(p, pts, count);
    float pad = max(eyeHeight * 0.25f, eyeWidth * 0.08f);
    float feather = max(eyeHeight * 0.35f, 0.004f);
    (void)aspectScale;
    return 1.0f - smoothstep(pad - feather * 0.5f, pad + feather, sd);
}

// Under-eye tear-trough crescent mask for a single eye.
// Starts 15% of eyeHeight BELOW lower eyelid (protects 卧蚕) and extends to 85% below.
// Weight is boosted toward the inner tear trough (side closest to faceCenter).
static float pbComputeDarkCircleCrescent(float2 uv,
                                         float2 eyeCenter,
                                         float eyeWidth,
                                         float eyeHeight,
                                         constant float2 *eyePts,
                                         uint eyeCount,
                                         float2 faceCenter,
                                         float2 axisDown,
                                         float2 aspectScale) {
    if (eyeCount < 3 || eyeWidth < 0.004f || eyeHeight < 0.002f) {
        return 0.0f;
    }

    // Approximate lower-lid reference in UV using the eye's bottom-most point projected onto axisDown
    float2 axisRight = float2(-axisDown.y, axisDown.x);
    if (dot(axisRight, float2(1.0f, 0.0f)) < 0.0f) {
        axisRight = -axisRight;
    }

    float maxDown = -1e9f;
    float minR = 1e9f;
    float maxR = -1e9f;
    for (uint i = 0; i < eyeCount; i++) {
        float2 rel = eyePts[i] - eyeCenter;
        float d = dot(rel, axisDown);
        float r = dot(rel, axisRight);
        maxDown = max(maxDown, d);
        minR = min(minR, r);
        maxR = max(maxR, r);
    }

    float2 pRel = uv - eyeCenter;
    float pDown = dot(pRel, axisDown);
    float pRight = dot(pRel, axisRight);

    // Distance below lower lid normalized by blink-stable eyeScale
    float offsetBelow = pDown - maxDown;
    float eyeScale = max(eyeHeight, eyeWidth * aspectScale.x * 0.42f);
    float tV = offsetBelow / max(eyeScale, 0.003f);
    if (tV <= 0.30f || tV >= 2.85f) {
        return 0.0f;
    }

    // Ultra-feathered Gaussian + C2-quintic crescent (no clipped plateau, keeps 卧蚕 untouched)
    float halfSpan = max(0.5f * (maxR - minR), eyeWidth * 0.45f);
    float midR = 0.5f * (minR + maxR);
    float uNorm = (pRight - midR) / max(halfSpan * 1.42f, 0.004f);
    if (abs(uNorm) >= 1.55f) {
        return 0.0f;
    }

    // Inner corner direction (towards faceCenter)
    float innerSign = (dot(faceCenter - eyeCenter, axisRight) >= 0.0f) ? 1.0f : -1.0f;
    // tInner: 1.0 near inner tear trough, 0.0 near outer corner
    float tInner = clamp(0.5f + 0.5f * innerSign * uNorm, 0.0f, 1.0f);
    float tearWeight = mix(0.68f, 1.00f, pbQuinticStep(0.10f, 0.85f, tInner));

    // Parabolic orbital contour follow + C2-quintic vertical envelope
    float tVAdj = tV + 0.22f * (uNorm * uNorm);
    float vStart = pbQuinticStep(0.32f, 0.95f, tVAdj);
    float vEnd   = 1.0f - pbQuinticStep(1.10f, 2.75f, tVAdj);
    // Smooth horizontal Gaussian (no abrupt corners)
    float hGauss = exp(-uNorm * uNorm * 1.65f) * (1.0f - pbQuinticStep(1.05f, 1.55f, abs(uNorm)));

    return clamp(vStart * vEnd * hGauss * tearWeight, 0.0f, 1.0f);
}

// ============================================================================
// Kernel 0: Pure GPU passthrough (when all sliders are 0 and debugView == 0)
// ============================================================================
kernel void pb_passthrough(texture2d<float, access::sample> inTex  [[texture(0)]],
                           texture2d<float, access::write>  outTex [[texture(1)]],
                           constant PBMetalUniforms         &u     [[buffer(0)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= u.dstWidth || gid.y >= u.dstHeight) {
        return;
    }
    float2 dstCenter = float2(gid) + 0.5f;
    float2 uv = u.dstOriginUV + u.dstStepU * dstCenter.x + u.dstStepV * dstCenter.y;
    float2 srcRes = float2((float)u.width, (float)u.height);
    float2 srcPx = uv * srcRes;
    if (srcPx.x < 0.0f || srcPx.x > srcRes.x || srcPx.y < 0.0f || srcPx.y > srcRes.y) {
        outTex.write(float4(0.0f), gid);
        return;
    }
    outTex.write(inTex.sample(kPBLinearSampler, uv), gid);
}

// ============================================================================
// Kernel 1: Single-pass inverse UV warp + warp-aligned 4-channel masks
// ============================================================================
kernel void pb_warp_and_masks(texture2d<float, access::sample> inTex         [[texture(0)]],
                              texture2d<float, access::write>  warpedTex     [[texture(1)]],
                              texture2d<float, access::write>  maskTex       [[texture(2)]],
                              texture2d<float, access::sample> personMaskTex [[texture(3)]],
                              constant PBMetalUniforms         &u            [[buffer(0)]],
                              constant PBFaceData              &face         [[buffer(1)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= u.width || gid.y >= u.height) {
        return;
    }

    float2 res = float2((float)u.width, (float)u.height);
    float2 uv = (float2(gid) + 0.5f) / res;

    if (face.hasFace == 0u || u.faceWeight <= 0.001f) {
        float4 src = inTex.sample(kPBLinearSampler, uv);
        warpedTex.write(src, gid);
        maskTex.write(float4(0.0f, 0.0f, 0.0f, 0.0f), gid);
        return;
    }

    float2 aspect = float2(u.aspectRatio, 1.0f);
    float2 pA = uv * aspect;
    float fw = u.faceWeight;
    float faceW = max(face.faceWidth, 0.05f);
    float2 totalDisp = float2(0.0f);

    uint nC = min(face.contourCount, (uint)PB_MAX_CONTOUR);
    uint mid = nC / 2;

    // Aspect-corrected local face coordinate frame (uX = horizontal / fWA, uY = vertical / fHA)
    float2 cA = face.faceCenter * aspect;
    float2 rawAxisA = face.faceAxisDown * aspect;
    float2 axisDownA = (length(rawAxisA) > 1e-5f) ? normalize(rawAxisA) : float2(0.0f, 1.0f);
    float2 axisRightA = float2(-axisDownA.y, axisDownA.x);
    if (axisRightA.x < 0.0f) {
        axisRightA = -axisRightA;
    }
    float fWA = faceW * u.aspectRatio;
    if (nC >= 3) {
        fWA = max(length((face.faceContour[nC - 1] - face.faceContour[0]) * aspect), faceW * u.aspectRatio * 0.5f);
    }
    float rawFHA = max(face.faceHeight, 0.05f);

    // Eye-anchored anatomical coordinate system (eX: -0.5..+0.5 width, eY: -0.78 hairline, 0 eyes, 1.0 chin)
    float2 eyeMid = (face.leftEyeCount >= 3 && face.rightEyeCount >= 3)
        ? 0.5f * (face.leftEyeCenter + face.rightEyeCenter)
        : (face.faceCenter - face.faceAxisDown * (0.18f * rawFHA));
    float2 eyeMidA = eyeMid * aspect;
    float2 chinPt = (nC >= 5) ? face.faceContour[mid] : (face.faceCenter + face.faceAxisDown * (0.5f * rawFHA));
    float rawEyeToChinA = max(dot((chinPt * aspect) - eyeMidA, axisDownA), 0.05f);

    // Mouth-opening stabilization: speaking drops chinPt without lengthening the skull.
    // Compensating jaw drop keeps eY, uY, eyeToChinA and fHA locked to the skull so the neck
    // and collar do not pump bigger/smaller on every syllable (zero effect when mouth is closed).
    float mouthOpenA = 0.0f;
    if (face.innerLipsCount >= 3) {
        float minLip =  1e9f;
        float maxLip = -1e9f;
        for (uint i = 0; i < face.innerLipsCount; i++) {
            float d = dot((face.innerLips[i] * aspect) - eyeMidA, axisDownA);
            minLip = min(minLip, d);
            maxLip = max(maxLip, d);
        }
        mouthOpenA = max(0.0f, maxLip - minLip);
    }
    float mouthDropA = clamp((mouthOpenA - 0.025f * fWA) * 0.60f, 0.0f, 0.16f * rawEyeToChinA);
    float eyeToChinA = max(rawEyeToChinA - mouthDropA, 0.05f);
    float fHA = max(rawFHA - mouthDropA, 0.05f);
    float2 stableCA = cA - axisDownA * (0.5f * mouthDropA);

    float2 relA = pA - stableCA;
    float uX = dot(relA, axisRightA) / max(fWA, 0.05f);
    float uY = dot(relA, axisDownA) / fHA;

    float2 relEyeA = pA - eyeMidA;
    float eX = dot(relEyeA, axisRightA) / max(fWA, 0.05f);
    float eY = dot(relEyeA, axisDownA) / eyeToChinA;

    // Full-head oval SDF warp mask (lower face polygon smoothly united with upper cranium/hairline dome)
    // + symmetric face-contour protection + crisp non-dilating Accurate person matte
    float warpBgProtect = 1.0f;
    float fullHeadSD = 1.0f;
    float rawContourSD = 1.0f;
    float faceCore = 0.0f;
    if (nC >= 5) {
        rawContourSD = pbPolygonSignedDistance(uv, face.faceContour, nC);
        float2 cranNorm = float2(eX / 0.53f, (eY + 0.26f) / 0.58f);
        float craniumSD = (length(cranNorm) - 1.0f) * (0.52f * faceW);
        float kUnion = max(0.045f * faceW, 1e-4f);
        float hU = clamp(0.5f + 0.5f * (craniumSD - rawContourSD) / kUnion, 0.0f, 1.0f);
        fullHeadSD = mix(craniumSD, rawContourSD, hU) - kUnion * hU * (1.0f - hU);

        float expand = clamp(u.maskExpand, -1.0f, 1.0f);
        float feather = clamp(u.maskFeather, 0.0f, 1.0f);

        // Default expand=0 centers slightly outside contour (+0.055W); negative shrinks cleanly inside face
        float edgeCenter = (expand >= 0.0f)
            ? mix(0.055f, 0.265f, expand)
            : mix(0.055f, -0.145f, -expand);
        edgeCenter *= faceW;

        // C2-smooth transition width (default 55 => 0.207W, prevents hair-wisp double-edge & collar notch/foldover)
        float featherW = mix(0.045f, 0.340f, feather) * faceW;
        float sdfMask = 1.0f - pbQuinticStep(edgeCenter - 0.5f * featherW,
                                             edgeCenter + 0.5f * featherW,
                                             fullHeadSD);

        if (u.hasPersonMask != 0u) {
            // Crisp, non-dilating 5-tap aspect-correct matte (designed for QualityLevelAccurate 2016x1512)
            float pCenter = personMaskTex.sample(kPBLinearSampler, uv).r;
            float mOffX = clamp(faceW * 0.022f, 0.0012f, 0.0035f);
            float mOffY = mOffX * u.aspectRatio;
            float pSmooth = pCenter * 0.40f
                          + personMaskTex.sample(kPBLinearSampler, clamp(uv + float2( mOffX, 0.0f), float2(0.0f), float2(1.0f))).r * 0.15f
                          + personMaskTex.sample(kPBLinearSampler, clamp(uv + float2(-mOffX, 0.0f), float2(0.0f), float2(1.0f))).r * 0.15f
                          + personMaskTex.sample(kPBLinearSampler, clamp(uv + float2(0.0f,  mOffY), float2(0.0f), float2(1.0f))).r * 0.15f
                          + personMaskTex.sample(kPBLinearSampler, clamp(uv + float2(0.0f, -mOffY), float2(0.0f), float2(1.0f))).r * 0.15f;
            float pMatte = pbQuinticStep(0.32f, 0.88f, pCenter) * pbQuinticStep(0.25f, 0.88f, pSmooth);

            // Strictly symmetric face-contour protection: jawline/chin slims evenly regardless of
            // whether a dark collar or background gap sits immediately outside the contour.
            float faceContourCore = 1.0f - pbQuinticStep(-0.005f * faceW, 0.025f * faceW, rawContourSD);
            float innerForehead = (1.0f - pbQuinticStep(0.34f, 0.44f, abs(eX)))
                                * pbQuinticStep(-0.62f, -0.42f, eY)
                                * (1.0f - pbQuinticStep(0.05f, 0.25f, eY));
            faceCore = max(faceContourCore, innerForehead);
            float personGate = max(faceCore, pMatte);
            warpBgProtect = sdfMask * personGate;
        } else {
            warpBgProtect = sdfMask;
        }
    }

    float2 dispSculptA = float2(0.0f);
    float sideSignE = (eX >= 0.0f) ? 1.0f : -1.0f;

    if (warpBgProtect > 0.001f) {
        // 1. 流畅脸 (smoothContour): focused 1D constrained Laplacian contour smoothing
        if (u.smoothContour > 0.001f && nC >= 5) {
            float r = clamp(fWA * 0.38f, 0.04f, 0.24f);
            float2 sumD = float2(0.0f);
            float sumW = 0.0f;
            for (uint i = 1; i + 1 < nC; i++) {
                if (i == mid) continue; // Keep chin tip anchored
                float2 cPtA = face.faceContour[i] * aspect;
                float dist = length(pA - cPtA);
                if (dist < r) {
                    float t = 1.0f - smoothstep(0.0f, r, dist);
                    float w = t * t;
                    float2 delta = face.smoothedContour[i] - face.faceContour[i];
                    sumD += (-delta) * w;
                    sumW += w;
                }
            }
            if (sumW > 1e-4f) {
                totalDisp += (sumD / max(1.0f, sumW)) * (u.smoothContour * 0.72f * fw * warpBgProtect);
            }
        }

        // 2. 小脸 (smallFace): whole-head 2D radial shrink toward inter-eye bridge
        if (u.smallFace > 0.001f && abs(eX) < 0.86f && eY > -0.98f && eY < 1.36f) {
            float smEnv = (1.0f - smoothstep(0.48f, 0.84f, abs(eX)))
                        * smoothstep(-0.96f, -0.36f, eY)
                        * (1.0f - smoothstep(0.94f, 1.34f, eY));
            dispSculptA += relEyeA * (u.smallFace * 0.052f * smEnv);
        }

        // 3. 瘦脸 (slimFace): calibrated cheek inward tuck + subtle lower-jaw lift
        if (u.slimFace > 0.001f && abs(uX) < 0.78f && uY > -0.32f && uY < 0.80f) {
            float xProfile = (uX / (0.16f + abs(uX))) * (1.0f - smoothstep(0.46f, 0.78f, abs(uX)));
            float yBellH = smoothstep(-0.30f, 0.06f, uY) * (1.0f - smoothstep(0.46f, 0.78f, uY));
            float eyeProtect = 1.0f - 0.88f * exp(-pow((uY + 0.24f) / 0.16f, 2.0f)) *
                               (1.0f - smoothstep(0.18f, 0.42f, abs(uX)));
            float yLiftProfile = smoothstep(-0.06f, 0.30f, uY) * (1.0f - smoothstep(0.48f, 0.78f, uY)) *
                                 (1.0f - smoothstep(0.32f, 0.72f, abs(uX)));
            dispSculptA += (axisRightA * (xProfile * yBellH * eyeProtect * 0.052f * fWA) +
                            axisDownA * (yLiftProfile * 0.022f * fWA)) * u.slimFace;
        }

        // 4. 窄脸 (narrowFace in [-1, +1]): full-height bilateral horizontal narrowing
        if (abs(u.narrowFace) > 0.001f && abs(eX) < 0.82f && eY > -0.52f && eY < 1.18f) {
            float nX = (eX / (0.18f + abs(eX))) * (1.0f - smoothstep(0.48f, 0.80f, abs(eX)));
            float nY = smoothstep(-0.50f, -0.04f, eY) * (1.0f - smoothstep(0.84f, 1.16f, eY));
            dispSculptA += axisRightA * (nX * nY * 0.036f * fWA * u.narrowFace);
        }

        // 5. 下颌线 (jawline): mandibular border inward + subtle upward contour tuck
        if (u.jawline > 0.001f && abs(eX) > 0.10f && abs(eX) < 0.76f && eY > 0.22f && eY < 1.14f) {
            float jlW = smoothstep(0.24f, 0.56f, eY) * (1.0f - smoothstep(0.86f, 1.12f, eY))
                      * smoothstep(0.12f, 0.30f, abs(eX)) * (1.0f - smoothstep(0.46f, 0.74f, abs(eX)));
            if (jlW > 1e-4f) {
                dispSculptA += normalize(axisRightA * sideSignE + axisDownA * 0.52f) * (0.032f * fWA * jlW * u.jawline);
            }
        }

        // 6. 下颌骨 (jawbone): gonial angle / square jaw corner inward + upward tuck
        if (u.jawbone > 0.001f && abs(eX) > 0.18f && abs(eX) < 0.78f && eY > 0.12f && eY < 0.94f) {
            float jbW = smoothstep(0.14f, 0.42f, eY) * (1.0f - smoothstep(0.68f, 0.92f, eY))
                      * smoothstep(0.20f, 0.38f, abs(eX)) * (1.0f - smoothstep(0.50f, 0.76f, abs(eX)));
            if (jbW > 1e-4f) {
                dispSculptA += normalize(axisRightA * sideSignE + axisDownA * 0.48f) * (0.034f * fWA * jbW * u.jawbone);
            }
        }

        // 7. 颧骨 (cheekbone): zygomatic arch outer cheekbone horizontal refinement
        if (u.cheekbone > 0.001f && abs(eX) > 0.20f && abs(eX) < 0.78f && eY > -0.22f && eY < 0.52f) {
            float cbW = smoothstep(-0.20f, 0.04f, eY) * (1.0f - smoothstep(0.26f, 0.50f, eY))
                      * smoothstep(0.22f, 0.40f, abs(eX)) * (1.0f - smoothstep(0.52f, 0.76f, abs(eX)));
            dispSculptA += axisRightA * (sideSignE * 0.030f * fWA * cbW * u.cheekbone);
        }

        // 8. 短脸 (shortFace): pure lower-2/3 vertical face lift upward toward eye line
        if (u.shortFace > 0.001f && abs(eX) < 0.80f && eY > 0.03f && eY < 1.38f) {
            float sfW = smoothstep(0.04f, 0.60f, eY) * (1.0f - smoothstep(0.96f, 1.36f, eY))
                      * (1.0f - smoothstep(0.40f, 0.78f, abs(eX)));
            dispSculptA += axisDownA * (0.052f * eyeToChinA * sfW * u.shortFace);
        }

        // 9. V脸 (vFace): bilateral lower-jawline oblique taper
        if (u.vFace > 0.001f && abs(uX) > 0.06f && abs(uX) < 0.70f && uY > 0.05f && uY < 0.78f) {
            float vEnvY = smoothstep(0.06f, 0.26f, uY) * (1.0f - smoothstep(0.50f, 0.76f, uY));
            float vEnvX = smoothstep(0.07f, 0.22f, abs(uX)) * (1.0f - smoothstep(0.40f, 0.68f, abs(uX)));
            float vW = vEnvX * vEnvY;
            if (vW > 1e-4f) {
                float sideSign = (uX >= 0.0f) ? 1.0f : -1.0f;
                float2 dirA = normalize(axisRightA * sideSign + axisDownA * 0.85f);
                dispSculptA += dirA * (0.042f * fWA * vW * u.vFace);
            }
        }

        // 10. 下巴长短 (chinLength in [-1, +1]): + shorter/up, - longer/down
        if (abs(u.chinLength) > 0.001f && abs(eX) < 0.50f && eY > 0.70f && eY < 1.36f) {
            float clW = smoothstep(0.72f, 0.94f, eY) * (1.0f - smoothstep(1.06f, 1.34f, eY))
                      * (1.0f - smoothstep(0.18f, 0.48f, abs(eX)));
            dispSculptA += axisDownA * (0.036f * eyeToChinA * clW * u.chinLength);
        }

        // 11. 下庭 (lowerCourt in [-1, +1]): philtrum + mouth + chin vertical proportion
        if (abs(u.lowerCourt) > 0.001f && abs(eX) < 0.74f && eY > 0.38f && eY < 1.34f) {
            float lcW = smoothstep(0.40f, 0.68f, eY) * (1.0f - smoothstep(0.98f, 1.32f, eY))
                      * (1.0f - smoothstep(0.36f, 0.72f, abs(eX)));
            dispSculptA += axisDownA * (0.034f * eyeToChinA * lcW * u.lowerCourt);
        }

        // 12. 中庭 (midCourt in [-1, +1]): nose/mid-face vertical proportion + lower-face follow-through
        if (abs(u.midCourt) > 0.001f && abs(eX) < 0.74f && eY > 0.03f && eY < 1.34f) {
            float mcNose = smoothstep(0.04f, 0.34f, eY) * (1.0f - smoothstep(0.48f, 0.78f, eY));
            float mcFollow = 0.62f * smoothstep(0.38f, 0.65f, eY) * (1.0f - smoothstep(0.96f, 1.32f, eY));
            float mcW = clamp(mcNose + mcFollow, 0.0f, 1.0f) * (1.0f - smoothstep(0.36f, 0.72f, abs(eX)));
            dispSculptA += axisDownA * (0.036f * eyeToChinA * mcW * u.midCourt);
        }

        // 13. 上庭 (upperCourt in [-1, +1]): forehead/hairline height (+ shorter/downward)
        if (abs(u.upperCourt) > 0.001f && abs(eX) < 0.76f && eY > -0.94f && eY < -0.01f) {
            float ucW = smoothstep(-0.92f, -0.50f, eY) * (1.0f - smoothstep(-0.20f, -0.02f, eY))
                      * (1.0f - smoothstep(0.38f, 0.74f, abs(eX)));
            dispSculptA += -axisDownA * (0.034f * eyeToChinA * ucW * u.upperCourt);
        }

        // 14. 发际线 (hairline in [-1, +1]): upper hairline lower/higher + temple corner rounding
        if (abs(u.hairline) > 0.001f && abs(eX) < 0.80f && eY > -1.00f && eY < -0.06f) {
            float hlW = smoothstep(-0.98f, -0.60f, eY) * (1.0f - smoothstep(-0.28f, -0.08f, eY))
                      * (1.0f - smoothstep(0.42f, 0.78f, abs(eX)));
            float cornerGain = (u.hairline >= 0.0f) ? 1.0f : 0.35f;
            dispSculptA += (-axisDownA * (0.032f * eyeToChinA) +
                            axisRightA * (clamp(eX * 1.6f, -1.0f, 1.0f) * 0.015f * fWA * cornerGain)) * (hlW * u.hairline);
        }

        // Soft-knee saturation prevents extreme distortion when stacking all 14 sliders simultaneously
        float limit = 0.115f * fWA;
        float dLen = length(dispSculptA);
        if (dLen > 1e-5f) {
            dispSculptA *= (limit / sqrt(limit * limit + dLen * dLen));
        }
        totalDisp += (dispSculptA * (fw * warpBgProtect)) / aspect;
    }

    // 4. 大眼 (bigEye): calibrated natural radial magnification protecting nose bridge & eyebrows
    if (u.bigEye > 0.001f && face.leftEyeCount >= 3 && face.rightEyeCount >= 3) {
        float interEyeDist = length((face.rightEyeCenter - face.leftEyeCenter) * aspect);
        float rL = min(face.leftEyeWidth * 1.95f * u.aspectRatio, interEyeDist * 0.45f);
        float rR = min(face.rightEyeWidth * 1.95f * u.aspectRatio, interEyeDist * 0.45f);

        float2 lA = face.leftEyeCenter * aspect;
        float2 vL = pA - lA;
        float dL = length(vL);
        if (dL < rL && rL > 1e-4f) {
            float t = 1.0f - smoothstep(0.0f, rL, dL);
            float scale = u.bigEye * 0.085f * fw * t * t;
            totalDisp += -(vL * scale) / aspect;
        }

        float2 rA = face.rightEyeCenter * aspect;
        float2 vR = pA - rA;
        float dR = length(vR);
        if (dR < rR && rR > 1e-4f) {
            float t = 1.0f - smoothstep(0.0f, rR, dR);
            float scale = u.bigEye * 0.085f * fw * t * t;
            totalDisp += -(vR * scale) / aspect;
        }
    }

    // Crown-only reverse-sampling guard: prevents hairline/upper-head warps from pulling
    // background roofs/trees downward while keeping lower-face jawline slimming 100% symmetric.
    if (u.hasPersonMask != 0u && nC >= 5 && dot(totalDisp, totalDisp) > 1e-10f) {
        float crownZone = 1.0f - pbQuinticStep(-0.46f, -0.28f, eY);
        if (crownZone > 0.001f) {
            float2 midUV = clamp(uv + totalDisp * 0.5f, float2(0.0f), float2(1.0f));
            float2 endUV = clamp(uv + totalDisp,        float2(0.0f), float2(1.0f));
            float pMid = personMaskTex.sample(kPBLinearSampler, midUV).r;
            float pEnd = personMaskTex.sample(kPBLinearSampler, endUV).r;
            float srcInPerson = pbQuinticStep(0.25f, 0.88f, min(pMid, pEnd));
            totalDisp *= mix(1.0f, srcInPerson, crownZone);
        }
    }

    float2 srcUV = clamp(uv + totalDisp, float2(0.0f), float2(1.0f));
    float4 warped = inTex.sample(kPBLinearSampler, srcUV);
    warpedTex.write(warped, gid);

    // Build warp-aligned masks evaluated at srcUV so masks track the warped face pixel-for-pixel
    float skinMask = 0.0f;
    float darkCircleMask = 0.0f;
    float teethMask = 0.0f;

    // A. Skin mask: contour polygon + forehead dome, minus eyes/brows/lips/nostrils, gated by skin color
    if (nC >= 5) {
        float contourSD = pbPolygonSignedDistance(srcUV, face.faceContour, nC);
        float feather = clamp(faceW * 0.08f, 0.008f, 0.035f);
        float lowerFace = 1.0f - smoothstep(-feather * 0.4f, feather, contourSD);

        // Extrapolated smooth forehead dome overlapping temples/brows seamlessly (zero horizontal seam)
        float2 topMid = 0.5f * (face.faceContour[0] + face.faceContour[nC - 1]);
        float2 fhCenter = topMid - face.faceAxisDown * (face.faceHeight * 0.08f);
        float2 fhRight = float2(-face.faceAxisDown.y, face.faceAxisDown.x);
        float2 relFh = srcUV - fhCenter;
        float fhX = dot(relFh, fhRight) / max(faceW * 0.50f, 0.01f);
        float fhY = dot(relFh, face.faceAxisDown) / max(face.faceHeight * 0.42f, 0.01f);
        float forehead = 1.0f - smoothstep(0.72f, 1.06f, length(float2(fhX, fhY)));

        // Subtle soft upper-neck extension below chin (skin-gated so collar stays untouched)
        float2 chinPt = face.faceContour[mid];
        float2 neckCenter = chinPt + face.faceAxisDown * (face.faceHeight * 0.16f);
        float2 relNk = srcUV - neckCenter;
        float nkX = dot(relNk, fhRight) / max(faceW * 0.40f, 0.01f);
        float nkY = dot(relNk, face.faceAxisDown) / max(face.faceHeight * 0.34f, 0.01f);
        float neckRegion = 1.0f - smoothstep(0.45f, 1.05f, length(float2(nkX, nkY)));

        float baseRegion = max(max(lowerFace, forehead), neckRegion * 0.65f);

        if (baseRegion > 0.001f) {
            // Soft feature cutouts
            float eyeL = pbComputeEyeCutout(srcUV, aspect, face.leftEye, face.leftEyeCount,
                                            face.leftEyeWidth, face.leftEyeHeight);
            float eyeR = pbComputeEyeCutout(srcUV, aspect, face.rightEye, face.rightEyeCount,
                                            face.rightEyeWidth, face.rightEyeHeight);

            float browCut = 0.0f;
            if (face.leftEyebrowCount >= 3) {
                float bsd = pbPolygonSignedDistance(srcUV, face.leftEyebrow, face.leftEyebrowCount);
                browCut = max(browCut, 1.0f - smoothstep(0.001f, 0.014f, bsd));
            }
            if (face.rightEyebrowCount >= 3) {
                float bsd = pbPolygonSignedDistance(srcUV, face.rightEyebrow, face.rightEyebrowCount);
                browCut = max(browCut, 1.0f - smoothstep(0.001f, 0.014f, bsd));
            }

            float lipCut = 0.0f;
            if (face.outerLipsCount >= 3) {
                float lsd = pbPolygonSignedDistance(srcUV, face.outerLips, face.outerLipsCount);
                lipCut = 1.0f - smoothstep(0.001f, 0.012f, lsd);
            }

            float nostrilCut = 0.0f;
            if (face.noseCount >= 3) {
                float nsd = pbPolygonSignedDistance(srcUV, face.nose, face.noseCount);
                nostrilCut = (1.0f - smoothstep(-0.004f, 0.008f, nsd)) * 0.72f;
            }

            float cutout = max(max(eyeL, eyeR), max(max(browCut, lipCut), nostrilCut));
            float skinColor = pbSkinLikelihood(warped.rgb);
            skinMask = clamp(baseRegion * (1.0f - cutout) * skinColor, 0.0f, 1.0f);
        }
    }

    // B. Under-eye tear-trough crescent mask (starts 15% eyeHeight below lower lid, protects 卧蚕)
    float dcL = pbComputeDarkCircleCrescent(srcUV, face.leftEyeCenter, face.leftEyeWidth, face.leftEyeHeight,
                                            face.leftEye, face.leftEyeCount, face.faceCenter, face.faceAxisDown, aspect);
    float dcR = pbComputeDarkCircleCrescent(srcUV, face.rightEyeCenter, face.rightEyeWidth, face.rightEyeHeight,
                                            face.rightEye, face.rightEyeCount, face.faceCenter, face.faceAxisDown, aspect);
    float rawDC = max(dcL, dcR);
    if (rawDC > 0.001f) {
        // Gate by skin likelihood so dark eyeglass frames crossing below the eye never halo
        float dcSkin = smoothstep(0.03f, 0.28f, pbSkinLikelihood(warped.rgb));
        darkCircleMask = clamp(rawDC * dcSkin, 0.0f, 1.0f);
    }

    // C. Teeth mask: expanded innerLips clipped strictly inside outerLips + calibrated tooth-color gate
    if (face.innerLipsCount >= 3) {
        float tSD = pbPolygonSignedDistance(srcUV, face.innerLips, face.innerLipsCount);
        float tFeather = clamp(faceW * 0.020f, 0.002f, 0.009f);
        float polyMask = 1.0f - smoothstep(-tFeather, tFeather * 0.6f, tSD);
        if (face.outerLipsCount >= 3) {
            float oSD = pbPolygonSignedDistance(srcUV, face.outerLips, face.outerLipsCount);
            polyMask *= (1.0f - smoothstep(-0.001f, 0.002f, oSD));
        }
        if (polyMask > 0.001f) {
            teethMask = clamp(polyMask * pbToothColorGate(warped.rgb), 0.0f, 1.0f);
        }
    }

    maskTex.write(float4(skinMask, darkCircleMask, teethMask, clamp(warpBgProtect, 0.0f, 1.0f)), gid);
}

// ============================================================================
// Kernels 2a & 2b: Half-res separable edge-preserving bilateral filter
// ============================================================================
kernel void pb_bilateral_h(texture2d<float, access::sample> srcTex [[texture(0)]],
                           texture2d<float, access::write>  dstTex [[texture(1)]],
                           constant PBMetalUniforms         &u     [[buffer(0)]],
                           uint2 gid [[thread_position_in_grid]]) {
    uint w = dstTex.get_width();
    uint h = dstTex.get_height();
    if (gid.x >= w || gid.y >= h) {
        return;
    }

    float2 res = float2((float)w, (float)h);
    float2 uv = (float2(gid) + 0.5f) / res;
    float stepScale = max(u.reservedF2.x, 1.0f);
    float2 stepUV = float2(stepScale / res.x, 0.0f);

    float4 center = srcTex.sample(kPBLinearSampler, uv);
    float3 sumC = center.rgb;
    float sumW = 1.0f;

    const float sigmaS = 4.6f;
    float sigmaR = mix(0.11f, 0.21f, clamp(u.skinSmooth, 0.0f, 1.0f));
    const float inv2S = 0.5f / (sigmaS * sigmaS);
    const float inv2R = 0.5f / (sigmaR * sigmaR);

    for (int i = -8; i <= 8; i++) {
        if (i == 0) continue;
        float2 off = stepUV * (float)i;
        float3 s = srcTex.sample(kPBLinearSampler, clamp(uv + off, float2(0.0f), float2(1.0f))).rgb;
        float3 diff = s - center.rgb;
        float ws = exp(-((float)(i * i)) * inv2S);
        float wr = exp(-dot(diff, diff) * inv2R);
        float wt = ws * wr;
        sumC += s * wt;
        sumW += wt;
    }
    dstTex.write(float4(sumC / max(sumW, 1e-5f), center.a), gid);
}

kernel void pb_bilateral_v(texture2d<float, access::sample> srcTex [[texture(0)]],
                           texture2d<float, access::write>  dstTex [[texture(1)]],
                           constant PBMetalUniforms         &u     [[buffer(0)]],
                           uint2 gid [[thread_position_in_grid]]) {
    uint w = dstTex.get_width();
    uint h = dstTex.get_height();
    if (gid.x >= w || gid.y >= h) {
        return;
    }

    float2 res = float2((float)w, (float)h);
    float2 uv = (float2(gid) + 0.5f) / res;
    float stepScale = max(u.reservedF2.x, 1.0f);
    float2 stepUV = float2(0.0f, stepScale / res.y);

    float4 center = srcTex.sample(kPBLinearSampler, uv);
    float3 sumC = center.rgb;
    float sumW = 1.0f;

    const float sigmaS = 4.6f;
    float sigmaR = mix(0.11f, 0.21f, clamp(u.skinSmooth, 0.0f, 1.0f));
    const float inv2S = 0.5f / (sigmaS * sigmaS);
    const float inv2R = 0.5f / (sigmaR * sigmaR);

    for (int i = -8; i <= 8; i++) {
        if (i == 0) continue;
        float2 off = stepUV * (float)i;
        float3 s = srcTex.sample(kPBLinearSampler, clamp(uv + off, float2(0.0f), float2(1.0f))).rgb;
        float3 diff = s - center.rgb;
        float ws = exp(-((float)(i * i)) * inv2S);
        float wr = exp(-dot(diff, diff) * inv2R);
        float wt = ws * wr;
        sumC += s * wt;
        sumW += wt;
    }
    dstTex.write(float4(sumC / max(sumW, 1e-5f), center.a), gid);
}

// ============================================================================
// Debug Overlay Helpers (Mode 1 & Mode 2)
// ============================================================================
static inline float3 pbBlendOver(float3 baseRgb, float3 overlayRgb, float alpha) {
    return mix(baseRgb, overlayRgb, clamp(alpha, 0.0f, 1.0f));
}

static inline float pbStrokeAlpha(float distPx, float halfWidthPx) {
    return 1.0f - smoothstep(halfWidthPx - 0.6f, halfWidthPx + 0.8f, distPx);
}

static float3 pbDrawPolyline(float3 rgb,
                             float2 pPx,
                             float2 res,
                             constant float2 *pts,
                             uint count,
                             bool closed,
                             float halfWidthPx,
                             float3 color,
                             float opacity) {
    if (count < 2) return rgb;
    float minDist = 1e9f;
    uint segCount = closed ? count : (count - 1);
    for (uint i = 0; i < segCount; i++) {
        uint j = (i + 1) % count;
        minDist = min(minDist, pbDistToSegment(pPx, pts[i] * res, pts[j] * res));
    }
    return pbBlendOver(rgb, color, pbStrokeAlpha(minDist, halfWidthPx) * opacity);
}

static float3 pbDrawBoundingBox(float3 rgb,
                                float2 pPx,
                                float2 res,
                                float4 boxUV,
                                float halfWidthPx,
                                float3 color,
                                float opacity) {
    float2 p0 = float2(boxUV.x, boxUV.y) * res;
    float2 p1 = float2(boxUV.z, boxUV.y) * res;
    float2 p2 = float2(boxUV.z, boxUV.w) * res;
    float2 p3 = float2(boxUV.x, boxUV.w) * res;
    float d = min(min(pbDistToSegment(pPx, p0, p1), pbDistToSegment(pPx, p1, p2)),
                  min(pbDistToSegment(pPx, p2, p3), pbDistToSegment(pPx, p3, p0)));
    return pbBlendOver(rgb, color, pbStrokeAlpha(d, halfWidthPx) * opacity);
}

static float3 pbDrawStatusBadge(float3 rgb, float2 pPx, float pxScale, float3 color) {
    float2 badgeCenter = float2(32.0f, 32.0f) * pxScale;
    float badgeDist = length(pPx - badgeCenter);
    float badgeRim  = 1.0f - smoothstep(10.5f * pxScale, 12.0f * pxScale, badgeDist);
    float badgeFill = 1.0f - smoothstep(8.5f * pxScale, 9.8f * pxScale, badgeDist);
    rgb = pbBlendOver(rgb, float3(0.05f, 0.06f, 0.08f), badgeRim * 0.85f);
    rgb = pbBlendOver(rgb, color, badgeFill);
    return rgb;
}

// ============================================================================
// Kernel 3: Frequency-separation composite + dark circles + whitening + teeth
// ============================================================================
kernel void pb_beauty_composite(texture2d<float, access::sample> warpedTex [[texture(0)]],
                                texture2d<float, access::sample> lowTex    [[texture(1)]],
                                texture2d<float, access::sample> maskTex   [[texture(2)]],
                                texture2d<float, access::write>  outTex    [[texture(3)]],
                                constant PBMetalUniforms         &u        [[buffer(0)]],
                                constant PBFaceData              &face     [[buffer(1)]],
                                uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= u.dstWidth || gid.y >= u.dstHeight) {
        return;
    }

    float2 dstCenter = float2(gid) + 0.5f;
    float2 uv = u.dstOriginUV + u.dstStepU * dstCenter.x + u.dstStepV * dstCenter.y;
    float2 srcRes = float2((float)u.width, (float)u.height);
    float2 srcPx = uv * srcRes;
    if (srcPx.x < 0.0f || srcPx.x > srcRes.x || srcPx.y < 0.0f || srcPx.y > srcRes.y) {
        outTex.write(float4(0.0f), gid);
        return;
    }

    float2 res = srcRes;
    float2 pPx = srcPx;

    float4 warped = warpedTex.sample(kPBLinearSampler, uv);
    float3 low = lowTex.sample(kPBLinearSampler, uv).rgb;
    float4 mask = maskTex.sample(kPBLinearSampler, uv); // r=skin, g=darkCircle, b=teeth
    float3 high = warped.rgb - low;
    float3 rgb = warped.rgb;
    float fw = u.faceWeight;

    if (face.hasFace != 0u && fw > 0.001f) {
        // 1. 磨皮 (Responsive face-adaptive H/L frequency separation + dark-pore & red-spot evening)
        if (u.skinSmooth > 0.001f && mask.r > 0.001f) {
            float sCurve = pow(clamp(u.skinSmooth, 0.0f, 1.0f), 0.82f);
            float s = clamp(sCurve * fw * mask.r, 0.0f, 1.0f);
            // Keep sharp structural edges (glasses, lashes, hair) crisp
            float hfMag = length(high);
            float edgeGuard = smoothstep(0.11f, 0.27f, hfMag);
            float poreKeep = mix(1.0f, mix(0.20f, 1.0f, edgeGuard), s);
            float3 adjHigh = high * poreKeep;
            // Soften dark pore pits and localized red blotchiness
            float pitLift = max(0.0f, -pbLuma(high)) * (0.14f * s * (1.0f - edgeGuard));
            float highRed = max(0.0f, high.r - max(high.g, high.b));
            adjHigh.r -= highRed * (0.42f * s * (1.0f - edgeGuard));
            float3 smoothed = low + adjHigh + float3(pitLift);
            rgb = mix(rgb, smoothed, clamp(s * 0.96f, 0.0f, 1.0f));
        }

        // 2. 祛黑眼圈 (Ultra-feathered glasses-proof local/cheek Dodge & Burn lift)
        if (u.darkCircle > 0.001f && mask.g > 0.001f) {
            float dLeft = length(uv - face.leftEyeCenter);
            float dRight = length(uv - face.rightEyeCenter);
            bool useLeft = (dLeft <= dRight);

            float2 eyeCenter = useLeft ? face.leftEyeCenter : face.rightEyeCenter;
            float eyeW = max(useLeft ? face.leftEyeWidth : face.rightEyeWidth, 0.01f);
            float eyeH = max(useLeft ? face.leftEyeHeight : face.rightEyeHeight, 0.005f);
            float eyeScale = max(eyeH, eyeW * u.aspectRatio * 0.42f);
            float2 axisRight = float2(-face.faceAxisDown.y, face.faceAxisDown.x);
            if (dot(axisRight, float2(1.0f, 0.0f)) < 0.0f) {
                axisRight = -axisRight;
            }

            // Soft 5-tap blur on mask.g while keeping 卧蚕 strictly 0.0
            float2 mStep = float2(0.15f * eyeScale / max(u.aspectRatio, 0.5f), 0.15f * eyeScale);
            float dcMaskBlur = mask.g * 0.36f
                             + maskTex.sample(kPBLinearSampler, clamp(uv + float2( mStep.x, 0.0f), float2(0.0f), float2(1.0f))).g * 0.16f
                             + maskTex.sample(kPBLinearSampler, clamp(uv + float2(-mStep.x, 0.0f), float2(0.0f), float2(1.0f))).g * 0.16f
                             + maskTex.sample(kPBLinearSampler, clamp(uv + float2(0.0f,  mStep.y), float2(0.0f), float2(1.0f))).g * 0.16f
                             + maskTex.sample(kPBLinearSampler, clamp(uv + float2(0.0f, -mStep.y), float2(0.0f), float2(1.0f))).g * 0.16f;
            float dcMaskSoft = dcMaskBlur * smoothstep(0.0f, 0.02f, mask.g);

            float3 curLow = low;
            float3 curHigh = rgb - low;
            float lLow = pbLuma(curLow);

            // Low-frequency skin & non-rim edge guard (prevents eyeglass rim halo)
            float lowSkin = smoothstep(0.08f, 0.42f, pbSkinLikelihood(low))
                          * smoothstep(0.08f, 0.24f, lLow);
            float rimEdgeGuard = 1.0f - smoothstep(0.10f, 0.24f, length(curHigh)) * 0.80f;
            float dcAmt = clamp(u.darkCircle * fw * dcMaskSoft * lowSkin * rimEdgeGuard, 0.0f, 1.0f);

            // 4 local surrounding skin reference points (stays inside glasses lens)
            float3 localSum = float3(0.0f);
            float localW = 0.0f;
            const float2 localOffsets[4] = {
                float2(-0.42f, 0.25f),
                float2( 0.42f, 0.25f),
                float2(-0.28f, 0.75f),
                float2( 0.28f, 0.75f)
            };
            for (int k = 0; k < 4; k++) {
                float2 refUV = clamp(uv + axisRight * (localOffsets[k].x * eyeW)
                                     + face.faceAxisDown * (localOffsets[k].y * eyeScale),
                                     float2(0.0f), float2(1.0f));
                float3 s = lowTex.sample(kPBLinearSampler, refUV).rgb;
                float sw = pbSkinLikelihood(s) * smoothstep(lLow * 0.85f, lLow * 1.02f, pbLuma(s));
                if (sw > 0.04f) {
                    localSum += s * sw;
                    localW += sw;
                }
            }

            // 3 nearby cheek points below tear trough
            float3 cheekSum = float3(0.0f);
            float cheekW = 0.0f;
            const float hOffsets[3] = { -0.30f, 0.0f, 0.30f };
            for (int k = 0; k < 3; k++) {
                float2 refUV = clamp(eyeCenter + axisRight * (hOffsets[k] * eyeW)
                                     + face.faceAxisDown * (eyeH * 0.5f + eyeScale * 1.85f),
                                     float2(0.0f), float2(1.0f));
                float3 s = lowTex.sample(kPBLinearSampler, refUV).rgb;
                float sw = pbSkinLikelihood(s) * smoothstep(0.14f, 0.28f, pbLuma(s));
                if (sw > 0.04f) {
                    cheekSum += s * sw;
                    cheekW += sw;
                }
            }

            float3 refRGB = curLow;
            bool hasLocal = (localW > 0.05f);
            bool hasCheek = (cheekW > 0.05f);
            if (hasLocal && hasCheek) {
                refRGB = mix(cheekSum / cheekW, localSum / localW, 0.55f);
            } else if (hasLocal) {
                refRGB = localSum / localW;
            } else if (hasCheek) {
                refRGB = cheekSum / cheekW;
            }

            float lRef = pbLuma(refRGB);
            // Saturation-preserving soft-capped Dodge & Burn lift (zero shadowFloor sticker)
            float deficit = max(0.0f, lRef - lLow);
            float liftCap = 0.175f;
            float rawLift = deficit * 0.78f;
            float lLift = (rawLift * liftCap) / (rawLift + liftCap + 1e-5f);
            float lTarget = lLow + lLift * dcAmt;
            float lScale = lTarget / max(lLow, 0.04f);
            float3 liftedLow = curLow * min(lScale, 1.48f);
            float3 refAtTargetLuma = refRGB * (lTarget / max(lRef, 0.04f));
            float chromaBlend = dcAmt * 0.28f * smoothstep(0.015f, 0.09f, deficit);
            float3 targetLow = mix(liftedLow, refAtTargetLuma, chromaBlend);

            rgb = targetLow + curHigh * mix(1.0f, 0.90f, dcAmt);
        }

        // 3. 美白 (Calibrated highlight-safe cool-ivory lift, B > G > R, zero blur loss)
        if (u.whitening > 0.001f && mask.r > 0.001f) {
            float wAmt = clamp(u.whitening * fw * mask.r, 0.0f, 1.0f);
            float3 c = max(rgb, float3(0.0f));
            float l = pbLuma(c);
            // Soft-shoulder lift protects highlights from clipping
            float lift = wAmt * 0.145f * (1.0f - smoothstep(0.68f, 1.02f, l));
            c += float3(lift) * (0.35f + 0.65f * clamp(c, 0.0f, 1.0f));
            // Calibrated cool-ivory de-yellowing
            float3 tint = float3(-0.008f, 0.004f, 0.018f) * wAmt;
            rgb = max(c + tint * (1.0f - smoothstep(0.85f, 1.0f, l)), float3(0.0f));
        }

        // 4. 白牙 (Yellow-only neutralization + pure neutral highlight-safe brightening, zero blue/purple cast)
        if (u.teethWhiten > 0.001f && mask.b > 0.001f) {
            float tAmt = clamp(u.teethWhiten * fw * mask.b, 0.0f, 1.0f);
            float3 c = max(rgb, float3(0.0f));
            float rgAvg = 0.5f * (c.r + c.g);
            float yellowExcess = max(0.0f, rgAvg - c.b);
            float3 deYellow = c;
            deYellow.b = min(min(c.r, c.g), c.b + yellowExcess * (tAmt * 0.88f));
            float lDeY = pbLuma(deYellow);
            float3 neutralTeeth = mix(deYellow, float3(lDeY), tAmt * 0.45f);
            float lift = 0.095f * tAmt * (1.0f - smoothstep(0.62f, 1.02f, lDeY)) * smoothstep(0.18f, 0.36f, lDeY);
            rgb = neutralTeeth + float3(lift);
        }
    }

    // Clamp softly against negative artifacts while preserving HDR > 1.0 highlights
    rgb = max(rgb, float3(0.0f));

    // Debug overlays
    float pxScale = clamp(res.y / 1080.0f, 0.75f, 3.0f);
    if (u.debugView == 1u) {
        if (face.hasFace != 0u) {
            rgb = pbDrawBoundingBox(rgb, pPx, res, face.boundingBoxUV,
                                    1.0f * pxScale, float3(0.13f, 0.83f, 0.93f), 0.75f);

            // Raw contour (emerald green #00F5A0)
            rgb = pbDrawPolyline(rgb, pPx, res, face.faceContour, face.contourCount,
                                 false, 1.25f * pxScale, float3(0.0f, 0.96f, 0.63f), 0.95f);

            // 1D constrained Laplacian smoothed target contour (vivid gold #FBBF24)
            rgb = pbDrawPolyline(rgb, pPx, res, face.smoothedContour, face.contourCount,
                                 false, 1.15f * pxScale, float3(0.98f, 0.75f, 0.14f), 0.95f);

            // Eyebrows (amber)
            rgb = pbDrawPolyline(rgb, pPx, res, face.leftEyebrow, face.leftEyebrowCount,
                                 false, 1.0f * pxScale, float3(0.98f, 0.75f, 0.14f), 0.85f);
            rgb = pbDrawPolyline(rgb, pPx, res, face.rightEyebrow, face.rightEyebrowCount,
                                 false, 1.0f * pxScale, float3(0.98f, 0.75f, 0.14f), 0.85f);

            // Eyes (sky blue)
            rgb = pbDrawPolyline(rgb, pPx, res, face.leftEye, face.leftEyeCount,
                                 true, 1.0f * pxScale, float3(0.22f, 0.74f, 0.97f), 0.95f);
            rgb = pbDrawPolyline(rgb, pPx, res, face.rightEye, face.rightEyeCount,
                                 true, 1.0f * pxScale, float3(0.22f, 0.74f, 0.97f), 0.95f);

            // Nose & crest (violet)
            rgb = pbDrawPolyline(rgb, pPx, res, face.nose, face.noseCount,
                                 false, 1.0f * pxScale, float3(0.75f, 0.52f, 0.99f), 0.88f);
            rgb = pbDrawPolyline(rgb, pPx, res, face.noseCrest, face.noseCrestCount,
                                 false, 0.9f * pxScale, float3(0.75f, 0.52f, 0.99f), 0.75f);

            // Lips (rose)
            rgb = pbDrawPolyline(rgb, pPx, res, face.outerLips, face.outerLipsCount,
                                 true, 1.0f * pxScale, float3(0.98f, 0.44f, 0.52f), 0.92f);
            rgb = pbDrawPolyline(rgb, pPx, res, face.innerLips, face.innerLipsCount,
                                 true, 0.85f * pxScale, float3(0.98f, 0.65f, 0.71f), 0.88f);

            // All 76 landmark dots
            float minDotDist = 1e9f;
            for (uint i = 0; i < face.allPointCount; i++) {
                minDotDist = min(minDotDist, length(pPx - face.allPoints[i] * res));
            }
            float outerDot = 1.0f - smoothstep(2.6f * pxScale, 3.6f * pxScale, minDotDist);
            float innerDot = 1.0f - smoothstep(1.5f * pxScale, 2.3f * pxScale, minDotDist);
            rgb = pbBlendOver(rgb, float3(0.05f, 0.06f, 0.08f), outerDot * 0.9f);
            rgb = pbBlendOver(rgb, float3(1.0f, 1.0f, 1.0f), innerDot);

            // Pupil crosshairs
            if (face.hasPupils != 0u) {
                float2 lp = face.leftPupil * res;
                float2 rp = face.rightPupil * res;
                float arm = 7.0f * pxScale;
                float dL = min(pbDistToSegment(pPx, lp - float2(arm, 0.0f), lp + float2(arm, 0.0f)),
                               pbDistToSegment(pPx, lp - float2(0.0f, arm), lp + float2(0.0f, arm)));
                float dR = min(pbDistToSegment(pPx, rp - float2(arm, 0.0f), rp + float2(arm, 0.0f)),
                               pbDistToSegment(pPx, rp - float2(0.0f, arm), rp + float2(0.0f, arm)));
                rgb = pbBlendOver(rgb, float3(0.0f, 0.96f, 1.0f), pbStrokeAlpha(min(dL, dR), 0.9f * pxScale));
            }
        }
        float3 statusColor = (face.hasFace != 0u) ? float3(0.0f, 0.92f, 0.52f)
                                                  : float3(0.96f, 0.25f, 0.25f);
        rgb = pbDrawStatusBadge(rgb, pPx, pxScale, statusColor);
    } else if (u.debugView == 2u) {
        // Real live mask heatmap:
        //   Amber  = skin mask (mask.r)
        //   Cyan   = tear-trough dark-circle crescent (mask.g)
        //   Magenta= HSV/YCbCr-gated teeth mask (mask.b)
        rgb = pbBlendOver(rgb, float3(0.98f, 0.58f, 0.16f), mask.r * 0.45f);
        rgb = pbBlendOver(rgb, float3(0.0f, 0.90f, 1.0f),   mask.g * 0.72f);
        rgb = pbBlendOver(rgb, float3(0.96f, 0.20f, 0.78f), mask.b * 0.82f);
        rgb = pbDrawStatusBadge(rgb, pPx, pxScale, float3(0.98f, 0.70f, 0.12f));
    } else if (u.debugView == 3u) {
        // Live warp mask view (shows exact effect of 遮罩扩展 & 遮罩羽化):
        //   Teal-emerald = active warp region (mask.a)
        //   Warm amber   = 50% feather boundary contour
        //   White line   = raw face contour reference
        float wm = clamp(mask.a, 0.0f, 1.0f);
        rgb = mix(rgb * 0.52f, rgb, wm);
        rgb = pbBlendOver(rgb, float3(0.06f, 0.92f, 0.72f), wm * 0.58f);
        float rim = 1.0f - smoothstep(0.02f, 0.07f, abs(wm - 0.5f));
        rgb = pbBlendOver(rgb, float3(1.0f, 0.88f, 0.28f), rim * 0.85f);
        if (face.hasFace != 0u) {
            rgb = pbDrawPolyline(rgb, pPx, res, face.faceContour, face.contourCount,
                                 false, 1.0f * pxScale, float3(1.0f, 1.0f, 1.0f), 0.65f);
        }
        rgb = pbDrawStatusBadge(rgb, pPx, pxScale, float3(0.06f, 0.92f, 0.72f));
    }

    outTex.write(float4(rgb, warped.a), gid);
}
