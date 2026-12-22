#ifndef PAOBEAUTY_FACE_GEOMETRY_H
#define PAOBEAUTY_FACE_GEOMETRY_H

#include "PBFaceTypes.h"

#ifdef __cplusplus
extern "C" {
#endif

// Computes derived anatomical anchors, side-profile/confidence attenuation weight,
// and the 1D constrained Laplacian smoothed contour curve (for 流畅脸).
void PBComputeDerivedFaceGeometry(PBFaceData *face);

#ifdef __cplusplus
}
#endif

#endif /* PAOBEAUTY_FACE_GEOMETRY_H */
