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
    float yawWeight = 1.0f - PBSmoothstep(0.65f, 1.15f, absYaw);
    float confWeight = PBSmoothstep(0.25f, 0.65f, face->confidence);
    face->faceWeight = fmaxf(0.0f, fminf(1.0f, yawWeight * confWeight));

    // 1D constrained Laplacian smoothing for 流畅脸 contour curve.
    // Anchors endpoints (0, N-1) and chin tip (N/2). Smooths protruding zygomatic/jaw
    // peaks inward and fills concave cheek hollows outward smoothly.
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
    const float alpha = 0.50f;
    const int iterations = 20;
    const float maxOffset = face->faceWidth * 0.052f;

    for (int iter = 0; iter < iterations; iter++) {
        next[0] = face->faceContour[0];
        next[n - 1] = face->faceContour[n - 1];
        next[mid] = face->faceContour[mid];

        for (uint32_t i = 1; i + 1 < n; i++) {
            if (i == mid) {
                continue;
            }
            // 1D discrete Laplacian neighbor average
            simd_float2 avg = 0.5f * (cur[i - 1] + cur[i + 1]);
            simd_float2 updated = cur[i] + (avg - cur[i]) * alpha;

            // Clamp maximum radial deviation from raw contour to keep natural likeness
            simd_float2 delta = updated - face->faceContour[i];
            float len = simd_length(delta);
            if (len > maxOffset && len > 1e-6f) {
                updated = face->faceContour[i] + delta * (maxOffset / len);
            }
            next[i] = updated;
        }
        for (uint32_t i = 0; i < n; i++) {
            cur[i] = next[i];
        }
    }

    for (uint32_t i = 0; i < n; i++) {
        face->smoothedContour[i] = cur[i];
    }
    for (uint32_t i = n; i < PB_MAX_CONTOUR; i++) {
        face->smoothedContour[i] = simd_make_float2(0.0f, 0.0f);
    }
}
