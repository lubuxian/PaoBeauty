#ifndef PAOBEAUTY_FACE_GEOMETRY_H
#define PAOBEAUTY_FACE_GEOMETRY_H

#include "PBFaceTypes.h"
#include <CoreGraphics/CoreGraphics.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

// Computes derived anatomical anchors, side-profile/confidence attenuation weight,
// and the 1D constrained Laplacian smoothed contour curve (for 流畅脸).
void PBComputeDerivedFaceGeometry(PBFaceData *face);

// Maps a Vision normalized bounding box inside roiPx (bottom-left coordinates)
// back to full-frame normalized [0,1]^2 coordinates relative to fullExtent.
CGRect PBMapROIBoxToFullNormalized(CGRect roiLocalBox, CGRect roiPx, CGRect fullExtent);

// Rejects collapsed or 180-degree inverted landmarks (common on small/wide-shot faces).
bool PBIsFaceLandmarksPlausible(const PBFaceData *face);

#ifdef __cplusplus
}
#endif

#endif /* PAOBEAUTY_FACE_GEOMETRY_H */
