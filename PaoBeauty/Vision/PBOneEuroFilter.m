#import "PBOneEuroFilter.h"
#import <math.h>
#import <string.h>

static const double kPBMaxStepSeconds = 0.15;
static const double kPBSameTimeEpsilon = 1e-5;
static const float  kPBMaxCenterJump = 0.25f;
static const float  kPBMaxSizeJump = 0.12f;
static const float  kPBSameTimePosEps = 0.015f;
static const float  kPBSameTimeSizeEps = 0.015f;
static const float  kPBPi = 3.14159265358979323846f;

typedef struct PBScalarFilterState {
    float xPrev;
    float dxPrev;
    uint32_t initialized;
} PBScalarFilterState;

static inline float PBAlpha(float cutoff, float dt) {
    float tau = 1.0f / (2.0f * kPBPi * fmaxf(cutoff, 1e-4f));
    return 1.0f / (1.0f + tau / fmaxf(dt, 1e-4f));
}

static inline float PBFilterScalar(PBScalarFilterState *st,
                                   float x,
                                   float dt,
                                   float minCutoff,
                                   float beta,
                                   float dCutoff) {
    if (!isfinite(x)) {
        return st->initialized ? st->xPrev : 0.0f;
    }
    if (!st->initialized) {
        st->xPrev = x;
        st->dxPrev = 0.0f;
        st->initialized = 1u;
        return x;
    }
    float dx = (x - st->xPrev) / fmaxf(dt, 1e-4f);
    float aD = PBAlpha(dCutoff, dt);
    float edx = aD * dx + (1.0f - aD) * st->dxPrev;
    float cutoff = minCutoff + beta * fabsf(edx);
    float aX = PBAlpha(cutoff, dt);
    float filtered = aX * x + (1.0f - aX) * st->xPrev;
    st->xPrev = filtered;
    st->dxPrev = edx;
    return filtered;
}

static inline simd_float2 PBFilterPoint(PBScalarFilterState *stX,
                                        PBScalarFilterState *stY,
                                        simd_float2 p,
                                        float dt,
                                        float minCutoff,
                                        float beta,
                                        float dCutoff) {
    float fx = PBFilterScalar(stX, p.x, dt, minCutoff, beta, dCutoff);
    float fy = PBFilterScalar(stY, p.y, dt, minCutoff, beta, dCutoff);
    return simd_make_float2(fx, fy);
}

static inline simd_float2 PBHeadAnchor(PBFaceData f, simd_float2 fallbackCenter) {
    if (f.hasPupils) {
        return 0.5f * (f.leftPupil + f.rightPupil);
    }
    if (f.leftEyeCount >= 3 && f.rightEyeCount >= 3) {
        simd_float2 sum = simd_make_float2(0.0f, 0.0f);
        uint32_t count = 0;
        for (uint32_t i = 0; i < f.leftEyeCount; i++) {
            sum += f.leftEye[i];
            count++;
        }
        for (uint32_t i = 0; i < f.rightEyeCount; i++) {
            sum += f.rightEye[i];
            count++;
        }
        if (count > 0) {
            return sum / (float)count;
        }
    }
    return fallbackCenter;
}

#define PB_POINT_FILTER_SLOTS ( \
    PB_MAX_ALL_POINTS + PB_MAX_CONTOUR + \
    PB_MAX_EYEBROW * 2 + PB_MAX_EYE * 2 + \
    PB_MAX_NOSE + PB_MAX_NOSE_CREST + \
    PB_MAX_OUTER_LIPS + PB_MAX_INNER_LIPS + \
    2 /* pupils */ + 2 /* bbox corners */ \
)

@interface PBOneEuroFilter () {
    PBScalarFilterState _xStates[PB_POINT_FILTER_SLOTS];
    PBScalarFilterState _yStates[PB_POINT_FILTER_SLOTS];
    PBScalarFilterState _yawState;
    PBScalarFilterState _rollState;
    PBScalarFilterState _confState;
    BOOL _hasPrev;
    double _prevTimeSec;
    simd_float2 _prevBoxCenter;
    simd_float2 _prevBoxSize;
    simd_float2 _prevHeadAnchor;
    PBFaceData _cachedFace;
    NSUInteger _resetCount;
    BOOL _hadRecentNoFace;
    double _lastNoFaceTimeSec;
    BOOL _reacquireActive;
    float _reacquireElapsed;
    float _reacquireWeight;
}
@end

@implementation PBOneEuroFilter

- (instancetype)init {
    return [self initWithMinCutoff:1.2f beta:2.0f dCutoff:1.5f];
}

- (instancetype)initWithMinCutoff:(float)minCutoff
                             beta:(float)beta
                          dCutoff:(float)dCutoff {
    if ((self = [super init])) {
        _minCutoff = minCutoff;
        _beta = beta;
        _dCutoff = dCutoff;
        [self reset];
    }
    return self;
}

- (BOOL)hasState {
    return _hasPrev;
}

- (NSUInteger)resetCount {
    return _resetCount;
}

- (float)reacquireWeight {
    return _reacquireWeight;
}

- (void)reset {
    memset(_xStates, 0, sizeof(_xStates));
    memset(_yStates, 0, sizeof(_yStates));
    memset(&_yawState, 0, sizeof(_yawState));
    memset(&_rollState, 0, sizeof(_rollState));
    memset(&_confState, 0, sizeof(_confState));
    memset(&_cachedFace, 0, sizeof(_cachedFace));
    _hasPrev = NO;
    _prevTimeSec = 0.0;
    _prevBoxCenter = simd_make_float2(0.0f, 0.0f);
    _prevBoxSize = simd_make_float2(0.0f, 0.0f);
    _prevHeadAnchor = simd_make_float2(0.0f, 0.0f);
    _hadRecentNoFace = NO;
    _lastNoFaceTimeSec = 0.0;
    _reacquireActive = NO;
    _reacquireElapsed = 0.0f;
    _reacquireWeight = 1.0f;
    _resetCount++;
}

- (PBFaceData)filterFace:(PBFaceData)raw
                  atTime:(CMTime)time
                 enabled:(BOOL)enabled {
    if (!enabled) {
        if (_hasPrev || _hadRecentNoFace || _reacquireActive) {
            [self reset];
        }
        return raw;
    }
    if (!raw.hasFace) {
        if (_hasPrev) {
            [self reset];
        }
        if (CMTIME_IS_NUMERIC(time)) {
            _hadRecentNoFace = YES;
            _lastNoFaceTimeSec = CMTimeGetSeconds(time);
            _reacquireWeight = 0.0f;
        } else {
            _hadRecentNoFace = NO;
            _lastNoFaceTimeSec = 0.0;
            _reacquireWeight = 1.0f;
        }
        _reacquireActive = NO;
        _reacquireElapsed = 0.0f;
        return raw;
    }

    double t = CMTIME_IS_NUMERIC(time) ? CMTimeGetSeconds(time) : NAN;
    simd_float2 boxCenter = simd_make_float2(0.5f * (raw.boundingBoxUV.x + raw.boundingBoxUV.z),
                                             0.5f * (raw.boundingBoxUV.y + raw.boundingBoxUV.w));
    simd_float2 boxSize = simd_make_float2(raw.boundingBoxUV.z - raw.boundingBoxUV.x,
                                           raw.boundingBoxUV.w - raw.boundingBoxUV.y);
    simd_float2 headAnchor = PBHeadAnchor(raw, boxCenter);

    BOOL shouldReset = NO;
    float dt = 1.0f / 30.0f;

    if (!_hasPrev || !isfinite(t)) {
        shouldReset = YES;
    } else {
        double rawDt = t - _prevTimeSec;
        if (fabs(rawDt) < kPBSameTimeEpsilon) {
            // Re-evaluating the same timeline timestamp (e.g. live slider drag while paused).
            // Return cache only if face position, scale, and landmark counts are unchanged;
            // otherwise reset immediately (never fall through to dt=1ms during Transform/Spatial Conform drags).
            if (_cachedFace.hasFace &&
                simd_length(boxCenter - _prevBoxCenter) < kPBSameTimePosEps &&
                simd_length(boxSize - _prevBoxSize) < kPBSameTimeSizeEps &&
                _cachedFace.allPointCount == raw.allPointCount &&
                _cachedFace.contourCount == raw.contourCount &&
                _cachedFace.leftEyeCount == raw.leftEyeCount &&
                _cachedFace.rightEyeCount == raw.rightEyeCount &&
                _cachedFace.outerLipsCount == raw.outerLipsCount &&
                _cachedFace.innerLipsCount == raw.innerLipsCount) {
                return _cachedFace;
            }
            shouldReset = YES;
        } else if (rawDt < -kPBSameTimeEpsilon || rawDt > kPBMaxStepSeconds) {
            shouldReset = YES;
        } else if (simd_length(boxCenter - _prevBoxCenter) > kPBMaxCenterJump ||
                   simd_length(boxSize - _prevBoxSize) > kPBMaxSizeJump) {
            shouldReset = YES;
        } else if (_cachedFace.allPointCount != raw.allPointCount ||
                   _cachedFace.contourCount != raw.contourCount ||
                   _cachedFace.leftEyeCount != raw.leftEyeCount ||
                   _cachedFace.rightEyeCount != raw.rightEyeCount ||
                   _cachedFace.outerLipsCount != raw.outerLipsCount ||
                   _cachedFace.innerLipsCount != raw.innerLipsCount) {
            shouldReset = YES;
        } else {
            dt = (float)fmax(rawDt, 1e-3);
        }
    }

    if (shouldReset) {
        BOOL sequentialFromNoFace = _hadRecentNoFace && isfinite(t) &&
                                    (t - _lastNoFaceTimeSec) > kPBSameTimeEpsilon &&
                                    (t - _lastNoFaceTimeSec) <= kPBMaxStepSeconds;
        float reacquireInitDt = sequentialFromNoFace ? (float)fmax(t - _lastNoFaceTimeSec, 1e-3) : 0.0f;

        [self reset];

        if (sequentialFromNoFace) {
            _reacquireActive = YES;
            _reacquireElapsed = reacquireInitDt;
            float s = fminf(1.0f, fmaxf(0.0f, _reacquireElapsed / 0.16f));
            _reacquireWeight = s * s * (3.0f - 2.0f * s);
            if (s >= 1.0f) {
                _reacquireActive = NO;
            }
        } else {
            _reacquireActive = NO;
            _reacquireElapsed = 0.0f;
            _reacquireWeight = 1.0f;
        }

        // Seed every scalar/point filter state with the reset frame so the very next
        // sequential frame starts smoothing immediately instead of passing raw through.
        float seedDt = 1.0f / 30.0f;
        NSUInteger seedSlot = 0;

        #define PB_SEED_ARRAY(FIELD, COUNT, MAX_COUNT) \
            for (uint32_t i = 0; i < (COUNT) && i < (MAX_COUNT); i++) { \
                (void)PBFilterPoint(&_xStates[seedSlot + i], &_yStates[seedSlot + i], \
                                    raw.FIELD[i], seedDt, _minCutoff, _beta, _dCutoff); \
            } \
            seedSlot += (MAX_COUNT);

        PB_SEED_ARRAY(allPoints,    raw.allPointCount,     PB_MAX_ALL_POINTS)
        PB_SEED_ARRAY(faceContour,  raw.contourCount,      PB_MAX_CONTOUR)
        PB_SEED_ARRAY(leftEyebrow,  raw.leftEyebrowCount,  PB_MAX_EYEBROW)
        PB_SEED_ARRAY(rightEyebrow, raw.rightEyebrowCount, PB_MAX_EYEBROW)
        PB_SEED_ARRAY(leftEye,      raw.leftEyeCount,      PB_MAX_EYE)
        PB_SEED_ARRAY(rightEye,     raw.rightEyeCount,     PB_MAX_EYE)
        PB_SEED_ARRAY(nose,         raw.noseCount,         PB_MAX_NOSE)
        PB_SEED_ARRAY(noseCrest,    raw.noseCrestCount,    PB_MAX_NOSE_CREST)
        PB_SEED_ARRAY(outerLips,    raw.outerLipsCount,    PB_MAX_OUTER_LIPS)
        PB_SEED_ARRAY(innerLips,    raw.innerLipsCount,    PB_MAX_INNER_LIPS)

        #undef PB_SEED_ARRAY

        if (raw.hasPupils) {
            (void)PBFilterPoint(&_xStates[seedSlot], &_yStates[seedSlot],
                                raw.leftPupil, seedDt, _minCutoff, _beta, _dCutoff);
            (void)PBFilterPoint(&_xStates[seedSlot + 1], &_yStates[seedSlot + 1],
                                raw.rightPupil, seedDt, _minCutoff, _beta, _dCutoff);
        }
        seedSlot += 2;
        (void)PBFilterPoint(&_xStates[seedSlot], &_yStates[seedSlot],
                            simd_make_float2(raw.boundingBoxUV.x, raw.boundingBoxUV.y),
                            seedDt, _minCutoff, _beta, _dCutoff);
        (void)PBFilterPoint(&_xStates[seedSlot + 1], &_yStates[seedSlot + 1],
                            simd_make_float2(raw.boundingBoxUV.z, raw.boundingBoxUV.w),
                            seedDt, _minCutoff, _beta, _dCutoff);
        (void)PBFilterScalar(&_yawState,  raw.yawRadians,  seedDt, _minCutoff, _beta, _dCutoff);
        (void)PBFilterScalar(&_rollState, raw.rollRadians, seedDt, _minCutoff, _beta, _dCutoff);
        (void)PBFilterScalar(&_confState, raw.confidence,  seedDt, _minCutoff, _beta, _dCutoff);

        _cachedFace = raw;
        _prevTimeSec = isfinite(t) ? t : 0.0;
        _prevBoxCenter = boxCenter;
        _prevBoxSize = boxSize;
        _prevHeadAnchor = headAnchor;
        _hasPrev = YES;
        return raw;
    }

    // Rigid-body translation feedforward anchored to skull-rigid eye midpoint:
    // fast camera/head pans track frame-1 translation with near-zero lag, while close-up
    // mouth-opening drops boxCenter/chin without falsely shifting the entire face filter.
    simd_float2 headDelta = headAnchor - _prevHeadAnchor;
    float headMove = simd_length(headDelta);
    if (headMove > 0.0025f) {
        float tMove = fminf(1.0f, fmaxf(0.0f, (headMove - 0.0025f) / (0.0070f - 0.0025f)));
        float panFollow = tMove * tMove * (3.0f - 2.0f * tMove);
        float shiftX = headDelta.x * panFollow;
        float shiftY = headDelta.y * panFollow;
        for (NSUInteger s = 0; s < PB_POINT_FILTER_SLOTS; s++) {
            if (_xStates[s].initialized) _xStates[s].xPrev += shiftX;
            if (_yStates[s].initialized) _yStates[s].xPrev += shiftY;
        }
    }

    PBFaceData out = raw;
    NSUInteger slot = 0;

    #define PB_FILTER_ARRAY(FIELD, COUNT, MAX_COUNT) \
        for (uint32_t i = 0; i < (COUNT) && i < (MAX_COUNT); i++) { \
            out.FIELD[i] = PBFilterPoint(&_xStates[slot + i], &_yStates[slot + i], \
                                         raw.FIELD[i], dt, _minCutoff, _beta, _dCutoff); \
        } \
        slot += (MAX_COUNT);

    PB_FILTER_ARRAY(allPoints,    raw.allPointCount,    PB_MAX_ALL_POINTS)
    PB_FILTER_ARRAY(faceContour,  raw.contourCount,     PB_MAX_CONTOUR)
    PB_FILTER_ARRAY(leftEyebrow,  raw.leftEyebrowCount, PB_MAX_EYEBROW)
    PB_FILTER_ARRAY(rightEyebrow, raw.rightEyebrowCount,PB_MAX_EYEBROW)
    PB_FILTER_ARRAY(leftEye,      raw.leftEyeCount,     PB_MAX_EYE)
    PB_FILTER_ARRAY(rightEye,     raw.rightEyeCount,    PB_MAX_EYE)
    PB_FILTER_ARRAY(nose,         raw.noseCount,        PB_MAX_NOSE)
    PB_FILTER_ARRAY(noseCrest,    raw.noseCrestCount,   PB_MAX_NOSE_CREST)
    PB_FILTER_ARRAY(outerLips,    raw.outerLipsCount,   PB_MAX_OUTER_LIPS)
    PB_FILTER_ARRAY(innerLips,    raw.innerLipsCount,   PB_MAX_INNER_LIPS)

    #undef PB_FILTER_ARRAY

    if (raw.hasPupils) {
        out.leftPupil  = PBFilterPoint(&_xStates[slot], &_yStates[slot],
                                       raw.leftPupil, dt, _minCutoff, _beta, _dCutoff);
        out.rightPupil = PBFilterPoint(&_xStates[slot + 1], &_yStates[slot + 1],
                                       raw.rightPupil, dt, _minCutoff, _beta, _dCutoff);
    }
    slot += 2;

    simd_float2 bMin = PBFilterPoint(&_xStates[slot], &_yStates[slot],
                                     simd_make_float2(raw.boundingBoxUV.x, raw.boundingBoxUV.y),
                                     dt, _minCutoff, _beta, _dCutoff);
    simd_float2 bMax = PBFilterPoint(&_xStates[slot + 1], &_yStates[slot + 1],
                                     simd_make_float2(raw.boundingBoxUV.z, raw.boundingBoxUV.w),
                                     dt, _minCutoff, _beta, _dCutoff);
    out.boundingBoxUV = simd_make_float4(bMin.x, bMin.y, bMax.x, bMax.y);

    out.yawRadians  = PBFilterScalar(&_yawState,  raw.yawRadians,  dt, 1.5f, 0.0f, 1.5f);
    out.rollRadians = PBFilterScalar(&_rollState, raw.rollRadians, dt, _minCutoff, _beta, _dCutoff);
    out.confidence  = PBFilterScalar(&_confState, raw.confidence,  dt, _minCutoff, _beta, _dCutoff);

    if (_reacquireActive) {
        _reacquireElapsed += dt;
        float s = fminf(1.0f, fmaxf(0.0f, _reacquireElapsed / 0.16f));
        _reacquireWeight = s * s * (3.0f - 2.0f * s);
        if (s >= 1.0f) {
            _reacquireActive = NO;
        }
    }

    _prevTimeSec = t;
    _prevBoxCenter = simd_make_float2(0.5f * (bMin.x + bMax.x), 0.5f * (bMin.y + bMax.y));
    _prevBoxSize = simd_make_float2(bMax.x - bMin.x, bMax.y - bMin.y);
    _prevHeadAnchor = PBHeadAnchor(out, _prevBoxCenter);
    _cachedFace = out;
    _hasPrev = YES;
    return out;
}

@end
