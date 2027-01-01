#include "PBFaceGeometry.h"
#include <math.h>
#include <string.h>

static inline float PBSmoothstep(float edge0, float edge1, float x) {
    float t = (x - edge0) / (edge1 - edge0);
    if (t < 0.0f) t = 0.0f;
    if (t > 1.0f) t = 1.0f;
    return t * t * (3.0f - 2.0f * t);
}

static inline simd_float2 PBMeanPoint(const simd_float2 *pts, uint32_t count) {
    if (!pts || count == 0) {
        return simd_make_float2(0.0f, 0.0f);
    }
    simd_float2 sum = simd_make_float2(0.0f, 0.0f);
    for (uint32_t i = 0; i < count; i++) {
        sum += pts[i];
    }
    return sum / (float)count;
}

static void PBEyeBounds(const simd_float2 *pts,
                        uint32_t count,
                        simd_float2 *outCenter,
                        float *outWidth,
                        float *outHeight) {
    if (!pts || count == 0) {
        *outCenter = simd_make_float2(0.0f, 0.0f);
        *outWidth = 0.0f;
        *outHeight = 0.0f;
        return;
    }
    float minX = pts[0].x, maxX = pts[0].x;
    float minY = pts[0].y, maxY = pts[0].y;
    for (uint32_t i = 1; i < count; i++) {
        minX = fminf(minX, pts[i].x);
        maxX = fmaxf(maxX, pts[i].x);
        minY = fminf(minY, pts[i].y);
        maxY = fmaxf(maxY, pts[i].y);
    }
    *outCenter = PBMeanPoint(pts, count);
    *outWidth = fmaxf(maxX - minX, 0.005f);
    *outHeight = fmaxf(maxY - minY, 0.003f);
}

void PBComputeDerivedFaceGeometry(PBFaceData *face) {
    if (!face || !face->hasFace) {
        return;
    }

    float boxW = fmaxf(face->boundingBoxUV.z - face->boundingBoxUV.x, 0.01f);
    float boxH = fmaxf(face->boundingBoxUV.w - face->boundingBoxUV.y, 0.01f);
    simd_float2 boxCenter = simd_make_float2(0.5f * (face->boundingBoxUV.x + face->boundingBoxUV.z),
                                             0.5f * (face->boundingBoxUV.y + face->boundingBoxUV.w));

    // Eye centers and dimensions
    PBEyeBounds(face->leftEye, face->leftEyeCount,
                &face->leftEyeCenter, &face->leftEyeWidth, &face->leftEyeHeight);
    PBEyeBounds(face->rightEye, face->rightEyeCount,
                &face->rightEyeCenter, &face->rightEyeWidth, &face->rightEyeHeight);

    if (face->hasPupils) {
        // Keep eye center anchored between polygon mean and pupil center for stability
        if (face->leftEyeCount > 0) {
            face->leftEyeCenter = simd_mix(face->leftEyeCenter, face->leftPupil, 0.35f);
        } else {
            face->leftEyeCenter = face->leftPupil;
        }
        if (face->rightEyeCount > 0) {
            face->rightEyeCenter = simd_mix(face->rightEyeCenter, face->rightPupil, 0.35f);
        } else {
            face->rightEyeCenter = face->rightPupil;
        }
    }

    // Face axis (brow midpoint -> chin tip) and center
    simd_float2 axisDown = simd_make_float2(0.0f, 1.0f);
    simd_float2 browMid = simd_make_float2(boxCenter.x, face->boundingBoxUV.y + 0.25f * boxH);
    if (face->leftEyebrowCount > 0 && face->rightEyebrowCount > 0) {
        browMid = 0.5f * (PBMeanPoint(face->leftEyebrow, face->leftEyebrowCount) +
                          PBMeanPoint(face->rightEyebrow, face->rightEyebrowCount));
    } else if (face->leftEyeCount > 0 && face->rightEyeCount > 0) {
        browMid = 0.5f * (face->leftEyeCenter + face->rightEyeCenter);
    }

    simd_float2 chin = simd_make_float2(boxCenter.x, face->boundingBoxUV.w);
    if (face->contourCount >= 5) {
        chin = face->faceContour[face->contourCount / 2];
    }

    simd_float2 rawAxis = chin - browMid;
    float axisLen = simd_length(rawAxis);
    if (axisLen > 0.01f && isfinite(axisLen)) {
        axisDown = rawAxis / axisLen;
    }
    face->faceAxisDown = axisDown;
    face->faceCenter = 0.5f * (browMid + chin);

    if (face->contourCount >= 3) {
        float w = simd_length(face->faceContour[face->contourCount - 1] - face->faceContour[0]);
        face->faceWidth = fmaxf(w, boxW * 0.5f);
    } else {
        face->faceWidth = boxW;
    }
    face->faceHeight = fmaxf(axisLen * 1.25f, boxH);

    // Side-profile (yaw) & confidence smooth attenuation weight
    float absYaw = fabsf(face->yawRadians);
    float yawWeight = 1.0f - PBSmoothstep(0.85f, 1.25f, absYaw);
    float confWeight = PBSmoothstep(0.25f, 0.65f, face->confidence);
    face->faceWeight = fmaxf(0.0f, fminf(1.0f, yawWeight * confWeight));

    // Taubin non-shrinking (lambda / mu) 1D contour smoothing for 流畅脸.
    // Anchors endpoints (0, N-1) and chin tip (N/2). Smooths local cheekbone/jaw bumps
    // and hollows without causing global convex face shrinkage at 100%.
    uint32_t n = face->contourCount;
    if (n > PB_MAX_CONTOUR) n = PB_MAX_CONTOUR;
    if (n < 5) {
        memcpy(face->smoothedContour, face->faceContour, sizeof(face->smoothedContour));
        return;
    }

    simd_float2 cur[PB_MAX_CONTOUR];
    simd_float2 next[PB_MAX_CONTOUR];
    for (uint32_t i = 0; i < n; i++) {
        cur[i] = face->faceContour[i];
    }

    const uint32_t mid = n / 2;
    const float lambda = 0.45f;
    const float mu = -0.47f;
    const int iterations = 8;
    const float maxOffset = face->faceWidth * 0.022f;

    for (int iter = 0; iter < iterations; iter++) {
        const float weights[2] = { lambda, mu };
        for (int pass = 0; pass < 2; pass++) {
            const float step = weights[pass];
            next[0] = face->faceContour[0];
            next[n - 1] = face->faceContour[n - 1];
            next[mid] = face->faceContour[mid];

            for (uint32_t i = 1; i + 1 < n; i++) {
                if (i == mid) {
                    continue;
                }
                simd_float2 avg = 0.5f * (cur[i - 1] + cur[i + 1]);
                next[i] = cur[i] + (avg - cur[i]) * step;
            }
            for (uint32_t i = 0; i < n; i++) {
                cur[i] = next[i];
            }
        }
    }

    // Clamp radial deviation only once after Taubin passes so +lambda/-mu cancellation stays exact
    for (uint32_t i = 0; i < n; i++) {
        simd_float2 delta = cur[i] - face->faceContour[i];
        float len = simd_length(delta);
        if (len > maxOffset && len > 1e-6f) {
            cur[i] = face->faceContour[i] + delta * (maxOffset / len);
        }
    }

    for (uint32_t i = 0; i < n; i++) {
        face->smoothedContour[i] = cur[i];
    }
    for (uint32_t i = n; i < PB_MAX_CONTOUR; i++) {
        face->smoothedContour[i] = simd_make_float2(0.0f, 0.0f);
    }
}

CGRect PBMapROIBoxToFullNormalized(CGRect roiLocalBox, CGRect roiPx, CGRect fullExtent) {
    if (fullExtent.size.width <= 1e-6 || fullExtent.size.height <= 1e-6 ||
        roiPx.size.width <= 0.0 || roiPx.size.height <= 0.0) {
        return CGRectZero;
    }
    CGFloat x = (roiPx.origin.x - fullExtent.origin.x + roiLocalBox.origin.x * roiPx.size.width) / fullExtent.size.width;
    CGFloat y = (roiPx.origin.y - fullExtent.origin.y + roiLocalBox.origin.y * roiPx.size.height) / fullExtent.size.height;
    CGFloat w = (roiLocalBox.size.width * roiPx.size.width) / fullExtent.size.width;
    CGFloat h = (roiLocalBox.size.height * roiPx.size.height) / fullExtent.size.height;
    return CGRectMake(x, y, w, h);
}

bool PBIsFaceLandmarksPlausible(const PBFaceData *face) {
    if (!face || !face->hasFace ||
        face->contourCount < 5 ||
        face->leftEyeCount < 3 ||
        face->rightEyeCount < 3) {
        return false;
    }
    float boxW = face->boundingBoxUV.z - face->boundingBoxUV.x;
    float boxH = face->boundingBoxUV.w - face->boundingBoxUV.y;
    if (!isfinite(boxW) || !isfinite(boxH) || boxW <= 1e-4f || boxH <= 1e-4f) {
        return false;
    }
    float spanW = simd_length(face->faceContour[face->contourCount - 1] - face->faceContour[0]);
    if (!isfinite(spanW) || (spanW / boxW) < 0.35f) {
        return false;
    }
    float eyeMidY = 0.5f * (PBMeanPoint(face->leftEye, face->leftEyeCount).y +
                            PBMeanPoint(face->rightEye, face->rightEyeCount).y);
    float chinY = face->faceContour[face->contourCount / 2].y;
    if (!isfinite(eyeMidY) || !isfinite(chinY)) {
        return false;
    }
    // For near-upright faces (|roll| < 1.0 rad), chin must sit cleanly below eyes in top-down UV.
    if (fabsf(face->rollRadians) < 1.0f && (chinY - eyeMidY) < 0.15f * boxH) {
        return false;
    }
    return true;
}
