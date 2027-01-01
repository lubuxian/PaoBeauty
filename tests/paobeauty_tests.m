#import <Foundation/Foundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <math.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>

#import <FxPlug/FxPlugSDK.h>
#import "PBParameters.h"
#import "PBFaceTypes.h"
#import "PBOneEuroFilter.h"
#import "PBFaceGeometry.h"
#import "PBVisionFaceAnalyzer.h"
#import "PBMetalRenderer.h"
#import "PBUpdateChecker.h"
#import "PaoBeautyPlugIn.h"

static int gPassed = 0;
static int gFailed = 0;

static void PBCheck(BOOL cond, const char *label, NSString *detail) {
    if (cond) {
        gPassed++;
        printf("[PASS] %s\n", label);
    } else {
        gFailed++;
        fprintf(stderr, "[FAIL] %s: %s\n", label, detail ? detail.UTF8String : "assertion failed");
    }
}

@interface PBMockHost : NSObject <PROAPIAccessing, FxParameterCreationAPI_v5, FxParameterRetrievalAPI_v6>
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *groups;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSDictionary *> *params;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, id> *values;
@property (nonatomic, assign) NSInteger depth;
@end

@implementation PBMockHost
- (instancetype)init {
    if ((self = [super init])) {
        _groups = [NSMutableArray array];
        _params = [NSMutableDictionary dictionary];
        _values = [NSMutableDictionary dictionary];
        _depth = 0;
    }
    return self;
}
- (nullable id)apiForProtocol:(Protocol *)apiProtocol {
    if (apiProtocol == @protocol(FxParameterCreationAPI_v5) ||
        apiProtocol == @protocol(FxParameterRetrievalAPI_v6)) return self;
    return nil;
}
- (BOOL)startParameterSubGroup:(NSString *)name parameterID:(UInt32)pid parameterFlags:(FxParameterFlags)flags {
    (void)flags; _depth++; [_groups addObject:@{@"id": @(pid), @"name": name}]; return YES;
}
- (BOOL)endParameterSubGroup { _depth--; return _depth >= 0; }
- (BOOL)addFloatSliderWithName:(NSString *)name parameterID:(UInt32)pid defaultValue:(double)d
                  parameterMin:(double)mn parameterMax:(double)mx sliderMin:(double)smn sliderMax:(double)smx
                         delta:(double)dt parameterFlags:(FxParameterFlags)flags {
    (void)smn; (void)smx; (void)dt; (void)flags;
    _params[@(pid)] = @{@"kind": @"float", @"name": name, @"default": @(d), @"min": @(mn), @"max": @(mx)};
    _values[@(pid)] = @(d);
    return YES;
}
- (BOOL)addToggleButtonWithName:(NSString *)name parameterID:(UInt32)pid defaultValue:(BOOL)d parameterFlags:(FxParameterFlags)flags {
    (void)flags; _params[@(pid)] = @{@"kind": @"bool", @"name": name, @"default": @(d)}; _values[@(pid)] = @(d); return YES;
}
- (BOOL)addPopupMenuWithName:(NSString *)name parameterID:(UInt32)pid defaultValue:(UInt32)d
                 menuEntries:(NSArray<NSString *> *)entries parameterFlags:(FxParameterFlags)flags {
    (void)flags; _params[@(pid)] = @{@"kind": @"popup", @"name": name, @"default": @(d), @"entries": entries}; _values[@(pid)] = @(d); return YES;
}
- (BOOL)addStringParameterWithName:(NSString *)name parameterID:(UInt32)pid defaultValue:(NSString *)d parameterFlags:(FxParameterFlags)flags {
    (void)flags; _params[@(pid)] = @{@"kind": @"string", @"name": name, @"default": d ?: @""}; _values[@(pid)] = d ?: @""; return YES;
}
- (BOOL)addPushButtonWithName:(NSString *)name parameterID:(UInt32)pid selector:(SEL)selector parameterFlags:(FxParameterFlags)flags {
    (void)flags; _params[@(pid)] = @{@"kind": @"button", @"name": name, @"selector": NSStringFromSelector(selector)}; return YES;
}
- (BOOL)getFloatValue:(double *)v fromParameter:(UInt32)pid atTime:(CMTime)t {
    (void)t; NSNumber *n = _values[@(pid)]; if (!n) return NO; *v = n.doubleValue; return YES;
}
- (BOOL)getIntValue:(int *)v fromParameter:(UInt32)pid atTime:(CMTime)t {
    (void)t; NSNumber *n = _values[@(pid)]; if (!n) return NO; *v = n.intValue; return YES;
}
- (BOOL)getBoolValue:(BOOL *)v fromParameter:(UInt32)pid atTime:(CMTime)t {
    (void)t; NSNumber *n = _values[@(pid)]; if (!n) return NO; *v = n.boolValue; return YES;
}
@end

static IOSurfaceRef PBCreateTestIOSurface(size_t w, size_t h, OSType fmt, size_t bpe) {
    size_t bpr = ((w * bpe) + 63) & ~((size_t)63);
    NSDictionary *props = @{
        (NSString *)kIOSurfaceWidth: @(w),
        (NSString *)kIOSurfaceHeight: @(h),
        (NSString *)kIOSurfaceBytesPerElement: @(bpe),
        (NSString *)kIOSurfaceBytesPerRow: @(bpr),
        (NSString *)kIOSurfacePixelFormat: @(fmt),
        (NSString *)kIOSurfaceAllocSize: @(bpr * h)
    };
    return IOSurfaceCreate((__bridge CFDictionaryRef)props);
}

static PBFaceData PBMakeRealisticFace(void) {
    PBFaceData f;
    memset(&f, 0, sizeof(f));
    f.hasFace = 1;
    f.hasPupils = 1;
    f.confidence = 0.98f;
    f.yawRadians = 0.0f;
    f.rollRadians = 0.0f;
    f.boundingBoxUV = simd_make_float4(0.30f, 0.20f, 0.70f, 0.82f);

    // 17-point realistic contour with a deliberate outward cheekbone bump at idx 2
    // and slight hollow at idx 4 so 1D Laplacian smoothing visibly pulls bump in & fills hollow out
    f.contourCount = 17;
    simd_float2 contour[17] = {
        {0.31f, 0.36f}, {0.30f, 0.43f}, {0.26f, 0.49f}, /* bump left */ {0.33f, 0.56f},
        {0.37f, 0.62f}, /* hollow left */ {0.38f, 0.69f}, {0.41f, 0.74f}, {0.45f, 0.78f},
        {0.50f, 0.80f}, /* chin tip idx 8 */
        {0.55f, 0.78f}, {0.59f, 0.74f}, {0.62f, 0.69f}, {0.65f, 0.62f}, {0.67f, 0.56f},
        {0.69f, 0.49f}, {0.70f, 0.43f}, {0.69f, 0.36f}
    };
    memcpy(f.faceContour, contour, sizeof(contour));

    // Left eyebrow & right eyebrow
    f.leftEyebrowCount = 4;
    f.leftEyebrow[0] = simd_make_float2(0.36f, 0.34f);
    f.leftEyebrow[1] = simd_make_float2(0.40f, 0.32f);
    f.leftEyebrow[2] = simd_make_float2(0.44f, 0.32f);
    f.leftEyebrow[3] = simd_make_float2(0.47f, 0.34f);
    f.rightEyebrowCount = 4;
    f.rightEyebrow[0] = simd_make_float2(0.53f, 0.34f);
    f.rightEyebrow[1] = simd_make_float2(0.56f, 0.32f);
    f.rightEyebrow[2] = simd_make_float2(0.60f, 0.32f);
    f.rightEyebrow[3] = simd_make_float2(0.64f, 0.34f);

    // Eyes: height = 0.05 (y: 0.39 to 0.44, center 0.415)
    f.leftEyeCount = 6;
    f.leftEye[0] = simd_make_float2(0.37f, 0.415f);
    f.leftEye[1] = simd_make_float2(0.40f, 0.39f);
    f.leftEye[2] = simd_make_float2(0.44f, 0.39f);
    f.leftEye[3] = simd_make_float2(0.46f, 0.415f);
    f.leftEye[4] = simd_make_float2(0.44f, 0.44f);
    f.leftEye[5] = simd_make_float2(0.40f, 0.44f);
    f.leftPupil = simd_make_float2(0.415f, 0.415f);

    f.rightEyeCount = 6;
    f.rightEye[0] = simd_make_float2(0.54f, 0.415f);
    f.rightEye[1] = simd_make_float2(0.56f, 0.39f);
    f.rightEye[2] = simd_make_float2(0.60f, 0.39f);
    f.rightEye[3] = simd_make_float2(0.63f, 0.415f);
    f.rightEye[4] = simd_make_float2(0.60f, 0.44f);
    f.rightEye[5] = simd_make_float2(0.56f, 0.44f);
    f.rightPupil = simd_make_float2(0.585f, 0.415f);

    // Nose
    f.noseCount = 4;
    f.nose[0] = simd_make_float2(0.47f, 0.56f);
    f.nose[1] = simd_make_float2(0.50f, 0.52f);
    f.nose[2] = simd_make_float2(0.53f, 0.56f);
    f.nose[3] = simd_make_float2(0.50f, 0.58f);

    // Outer & inner lips (y: 0.65 to 0.72)
    f.outerLipsCount = 4;
    f.outerLips[0] = simd_make_float2(0.43f, 0.68f);
    f.outerLips[1] = simd_make_float2(0.50f, 0.64f);
    f.outerLips[2] = simd_make_float2(0.57f, 0.68f);
    f.outerLips[3] = simd_make_float2(0.50f, 0.73f);

    f.innerLipsCount = 4;
    f.innerLips[0] = simd_make_float2(0.44f, 0.685f);
    f.innerLips[1] = simd_make_float2(0.50f, 0.655f);
    f.innerLips[2] = simd_make_float2(0.56f, 0.685f);
    f.innerLips[3] = simd_make_float2(0.50f, 0.715f);

    f.allPointCount = 3;
    f.allPoints[0] = f.faceContour[8];
    f.allPoints[1] = f.leftPupil;
    f.allPoints[2] = f.rightPupil;

    PBComputeDerivedFaceGeometry(&f);
    return f;
}

static void PBTest1EuroAndGeometry(void) {
    // 1. 1-Euro smoothing reduces jitter & resets cleanly on scrub jump > 0.15s
    PBOneEuroFilter *filter = [[PBOneEuroFilter alloc] init];
    PBFaceData f0 = PBMakeRealisticFace();
    PBFaceData r0 = [filter filterFace:f0 atTime:CMTimeMake(0, 30) enabled:YES];
    NSUInteger resetsAfterInit = filter.resetCount;
    PBCheck(fabsf(r0.leftPupil.x - f0.leftPupil.x) < 1e-5f, "one_euro.initial_passthrough", @"First frame should match raw");

    // Small jitter next frame (dt = 1/30s = 0.033s) should be heavily damped
    PBFaceData f1 = f0;
    f1.leftPupil.x += 0.02f;
    PBFaceData r1 = [filter filterFace:f1 atTime:CMTimeMake(1, 30) enabled:YES];
    float deltaFiltered = fabsf(r1.leftPupil.x - r0.leftPupil.x);
    PBCheck(deltaFiltered < 0.015f && deltaFiltered > 0.001f, "one_euro.damps_jitter",
            [NSString stringWithFormat:@"Expected damped delta in (0.001, 0.015), got %f", deltaFiltered]);
    PBCheck(filter.resetCount == resetsAfterInit, "one_euro.no_reset_sequential", @"Sequential frame should not reset");

    // Same timestamp re-evaluation returns cached state
    PBFaceData r1Same = [filter filterFace:f1 atTime:CMTimeMake(1, 30) enabled:YES];
    PBCheck(fabsf(r1Same.leftPupil.x - r1.leftPupil.x) < 1e-6f, "one_euro.same_time_cached", @"Same timestamp should return cached");

    // Jump > 0.15s (e.g. scrub to +1.0s) MUST reset filter state
    PBFaceData fJump = f0;
    fJump.leftPupil.x += 0.05f;
    PBFaceData rJump = [filter filterFace:fJump atTime:CMTimeMake(30, 30) enabled:YES];
    PBCheck(filter.resetCount == resetsAfterInit + 1, "one_euro.resets_on_scrub_jump", @"Scrub > 0.15s must reset");
    PBCheck(fabsf(rJump.leftPupil.x - fJump.leftPupil.x) < 1e-5f, "one_euro.no_ghost_after_scrub", @"Post-scrub must equal raw");

    // Backward seek MUST reset filter state
    PBFaceData fBack = f0;
    fBack.leftPupil.x -= 0.03f;
    [filter filterFace:fBack atTime:CMTimeMake(10, 30) enabled:YES];
    PBCheck(filter.resetCount == resetsAfterInit + 2, "one_euro.resets_on_backward_seek", @"Backward seek must reset");

    // Same-timestamp reframe (Transform Position / Spatial Conform shift) MUST reset instead of freezing at dt=1ms
    CMTime tPaused = CMTimeMake(15, 30);
    PBFaceData fRef = f0;
    [filter filterFace:fRef atTime:tPaused enabled:YES];
    NSUInteger resetsBeforeReframe = filter.resetCount;
    PBFaceData fShifted = fRef;
    fShifted.boundingBoxUV.y += 0.08f;
    fShifted.boundingBoxUV.w += 0.08f;
    for (uint32_t i = 0; i < fShifted.contourCount; i++) {
        fShifted.faceContour[i].y += 0.08f;
    }
    for (uint32_t i = 0; i < fShifted.allPointCount; i++) {
        fShifted.allPoints[i].y += 0.08f;
    }
    fShifted.leftPupil.y += 0.08f;
    fShifted.rightPupil.y += 0.08f;
    PBFaceData rShifted = [filter filterFace:fShifted atTime:tPaused enabled:YES];
    PBCheck(filter.resetCount == resetsBeforeReframe + 1 &&
            fabsf(rShifted.faceContour[8].y - fShifted.faceContour[8].y) < 1e-5f,
            "one_euro.same_time_reframe_resets",
            [NSString stringWithFormat:@"resets=%lu->%lu chinY=%.4f expect=%.4f",
             (unsigned long)resetsBeforeReframe, (unsigned long)filter.resetCount,
             rShifted.faceContour[8].y, fShifted.faceContour[8].y]);

    // Same-timestamp scale change (identical boxCenter, 1.7x bbox/contour size) MUST reset immediately
    NSUInteger resetsBeforeScale = filter.resetCount;
    simd_float2 cRef = simd_make_float2(0.5f * (fShifted.boundingBoxUV.x + fShifted.boundingBoxUV.z),
                                        0.5f * (fShifted.boundingBoxUV.y + fShifted.boundingBoxUV.w));
    simd_float2 halfRef = simd_make_float2(0.5f * (fShifted.boundingBoxUV.z - fShifted.boundingBoxUV.x),
                                           0.5f * (fShifted.boundingBoxUV.w - fShifted.boundingBoxUV.y));
    PBFaceData fScaled = fShifted;
    fScaled.boundingBoxUV = simd_make_float4(cRef.x - halfRef.x * 1.7f, cRef.y - halfRef.y * 1.7f,
                                             cRef.x + halfRef.x * 1.7f, cRef.y + halfRef.y * 1.7f);
    for (uint32_t i = 0; i < fScaled.contourCount; i++) {
        fScaled.faceContour[i] = cRef + (fScaled.faceContour[i] - cRef) * 1.7f;
    }
    PBFaceData rScaled = [filter filterFace:fScaled atTime:tPaused enabled:YES];
    PBCheck(filter.resetCount == resetsBeforeScale + 1 &&
            fabsf(rScaled.faceContour[8].y - fScaled.faceContour[8].y) < 1e-5f,
            "one_euro.same_time_scale_change_resets",
            [NSString stringWithFormat:@"resets=%lu->%lu chinY=%.4f expect=%.4f",
             (unsigned long)resetsBeforeScale, (unsigned long)filter.resetCount,
             rScaled.faceContour[8].y, fScaled.faceContour[8].y]);

    // Sequential jump-cut scale change (identical center, +0.20 size jump) MUST reset immediately
    NSUInteger resetsBeforeJumpScale = filter.resetCount;
    PBFaceData fJumpScale = fScaled;
    fJumpScale.boundingBoxUV.x -= 0.08f;
    fJumpScale.boundingBoxUV.z += 0.08f;
    fJumpScale.boundingBoxUV.y -= 0.08f;
    fJumpScale.boundingBoxUV.w += 0.08f;
    fJumpScale.faceContour[8].y += 0.08f;
    PBFaceData rJumpScale = [filter filterFace:fJumpScale atTime:CMTimeMake(16, 30) enabled:YES];
    PBCheck(filter.resetCount == resetsBeforeJumpScale + 1 &&
            fabsf(rJumpScale.faceContour[8].y - fJumpScale.faceContour[8].y) < 1e-5f,
            "one_euro.jump_cut_scale_resets",
            [NSString stringWithFormat:@"resets=%lu->%lu chinY=%.4f expect=%.4f",
             (unsigned long)resetsBeforeJumpScale, (unsigned long)filter.resetCount,
             rJumpScale.faceContour[8].y, fJumpScale.faceContour[8].y]);

    // Fast head motion (0.75 UV/s = +0.025 UV/frame at 30fps) must track with low lag
    [filter reset];
    PBFaceData fMove = f0;
    PBFaceData rMove = [filter filterFace:fMove atTime:CMTimeMake(100, 30) enabled:YES];
    for (int k = 1; k <= 5; k++) {
        fMove.boundingBoxUV.x += 0.025f;
        fMove.boundingBoxUV.z += 0.025f;
        fMove.leftPupil.x += 0.025f;
        fMove.rightPupil.x += 0.025f;
        for (uint32_t i = 0; i < fMove.contourCount; i++) {
            fMove.faceContour[i].x += 0.025f;
        }
        rMove = [filter filterFace:fMove atTime:CMTimeMake(100 + k, 30) enabled:YES];
    }
    float motionLag = fabsf(rMove.leftPupil.x - fMove.leftPupil.x);
    PBCheck(motionLag < 0.005f, "one_euro.fast_motion_low_lag",
            [NSString stringWithFormat:@"lag=%.4f (expect < 0.0050)", motionLag]);

    // Quantized yaw step (-0.79 -> -1.57 rad) & sequential NO_FACE -> FACE reacquire must glide smoothly
    {
        [filter reset];
        PBFaceData fYaw = f0;
        fYaw.yawRadians = -0.79f;
        for (int k = 0; k < 5; k++) {
            [filter filterFace:fYaw atTime:CMTimeMake(k, 30) enabled:YES];
        }
        fYaw.yawRadians = -1.57f;
        float yawWts[7];
        for (int k = 0; k < 7; k++) {
            PBFaceData rf = [filter filterFace:fYaw atTime:CMTimeMake(5 + k, 30) enabled:YES];
            PBComputeDerivedFaceGeometry(&rf);
            yawWts[k] = rf.faceWeight;
        }
        BOOL yawMono = (yawWts[0] > 0.15f && yawWts[0] < 0.92f) && (yawWts[6] < 0.15f);
        for (int k = 1; k < 7; k++) {
            if (yawWts[k] > yawWts[k - 1] + 1e-4f) yawMono = NO;
        }

        // Test B: NO_FACE -> sequential FACE fade-in vs non-sequential reset (1.0 immediately)
        PBFaceData noFace;
        memset(&noFace, 0, sizeof(noFace));
        [filter filterFace:noFace atTime:CMTimeMake(30, 30) enabled:YES];
        PBFaceData fBackFace = f0;
        fBackFace.yawRadians = 0.0f;
        [filter filterFace:fBackFace atTime:CMTimeMake(31, 30) enabled:YES];
        float w1 = filter.reacquireWeight;
        float wLast = w1;
        for (int k = 2; k <= 8; k++) {
            [filter filterFace:fBackFace atTime:CMTimeMake(30 + k, 30) enabled:YES];
            wLast = filter.reacquireWeight;
        }
        [filter reset];
        float wReset = filter.reacquireWeight;
        PBCheck(yawMono && w1 > 0.0f && w1 < 0.35f && wLast > 0.99f && wReset == 1.0f,
                "one_euro.yaw_step_and_reacquire_smooth",
                [NSString stringWithFormat:@"yaw=[%.2f,%.2f,%.2f,%.2f] reacq1=%.2f reacqEnd=%.2f reset=%.2f",
                 yawWts[0], yawWts[1], yawWts[2], yawWts[6], w1, wLast, wReset]);
    }

    // Close-up mouth opening drops bbox bottom & chin while eyes stay fixed: must NOT trigger pan feedforward
    {
        [filter reset];
        PBFaceData fClosed = f0;
        [filter filterFace:fClosed atTime:CMTimeMake(200, 30) enabled:YES];
        PBFaceData fOpen = fClosed;
        fOpen.boundingBoxUV.w += 0.03f;
        fOpen.faceContour[8].y += 0.03f;
        PBFaceData rOpen = [filter filterFace:fOpen atTime:CMTimeMake(201, 30) enabled:YES];
        float eyeShift = fabsf(rOpen.leftPupil.y - fClosed.leftPupil.y);
        float chinDelta = fabsf(rOpen.faceContour[8].y - fClosed.faceContour[8].y);
        PBCheck(eyeShift < 1e-4f && chinDelta < 0.022f,
                "one_euro.mouth_open_no_false_pan_feedforward",
                [NSString stringWithFormat:@"eyeShift=%.5f chinDelta=%.4f (expect <0.022)", eyeShift, chinDelta]);
    }

    // 2. 1D Laplacian contour smoothing anchors & bump/hollow direction
    PBFaceData g = PBMakeRealisticFace();
    PBCheck(simd_length(g.smoothedContour[0] - g.faceContour[0]) < 1e-5f, "contour.anchor_left_temple", @"Start anchored");
    PBCheck(simd_length(g.smoothedContour[16] - g.faceContour[16]) < 1e-5f, "contour.anchor_right_temple", @"End anchored");
    PBCheck(simd_length(g.smoothedContour[8] - g.faceContour[8]) < 1e-5f, "contour.anchor_chin_tip", @"Chin anchored");
    // Outward bump at idx 2 (x=0.26) must pull inward (larger x)
    PBCheck(g.smoothedContour[2].x > g.faceContour[2].x + 0.005f, "contour.bump_pulled_inward",
            [NSString stringWithFormat:@"raw=%.4f smooth=%.4f", g.faceContour[2].x, g.smoothedContour[2].x]);
    // Hollow at idx 4 (x=0.37) must push outward (smaller x) or smooth toward neighbors
    PBCheck(g.smoothedContour[4].x < g.faceContour[4].x - 0.001f, "contour.hollow_pushed_outward",
            [NSString stringWithFormat:@"raw=%.4f smooth=%.4f", g.faceContour[4].x, g.smoothedContour[4].x]);

    // 3. Yaw & confidence attenuation
    PBFaceData side = g;
    side.yawRadians = 1.3f;
    PBComputeDerivedFaceGeometry(&side);
    PBCheck(side.faceWeight < 0.01f, "geometry.side_profile_attenuated",
            [NSString stringWithFormat:@"Expected ~0, got %f", side.faceWeight]);

    PBFaceData lowConf = g;
    lowConf.confidence = 0.2f;
    PBComputeDerivedFaceGeometry(&lowConf);
    PBCheck(lowConf.faceWeight < 0.01f, "geometry.low_confidence_attenuated",
            [NSString stringWithFormat:@"Expected ~0, got %f", lowConf.faceWeight]);

    // 4. Two-stage ROI box mapping back to full-frame normalized coordinates
    CGRect fullExt = CGRectMake(0.0, 0.0, 1920.0, 1080.0);
    CGRect roiPx = CGRectMake(640.0, 320.0, 480.0, 480.0);
    CGRect localBox = CGRectMake(0.25, 0.25, 0.50, 0.50);
    CGRect mapped = PBMapROIBoxToFullNormalized(localBox, roiPx, fullExt);
    BOOL mapOK = fabs(mapped.origin.x - (760.0 / 1920.0)) < 1e-5 &&
                 fabs(mapped.origin.y - (440.0 / 1080.0)) < 1e-5 &&
                 fabs(mapped.size.width - (240.0 / 1920.0)) < 1e-5 &&
                 fabs(mapped.size.height - (240.0 / 1080.0)) < 1e-5;
    PBCheck(mapOK, "vision.roi_box_mapping_exact",
            [NSString stringWithFormat:@"mapped=(%.5f,%.5f,%.5f,%.5f)",
             mapped.origin.x, mapped.origin.y, mapped.size.width, mapped.size.height]);

    // 5. Landmark plausibility guard accepts upright face, rejects upside-down & collapsed landmarks
    PBFaceData inverted = g;
    inverted.rollRadians = 0.0f;
    inverted.faceContour[8].y = 0.22f; // Above eye line (0.415) in top-down UV
    PBFaceData collapsed = g;
    collapsed.faceContour[0] = simd_make_float2(0.46f, 0.50f);
    collapsed.faceContour[16] = simd_make_float2(0.54f, 0.50f); // spanW=0.08 / boxW=0.40 = 0.20 < 0.35
    PBCheck(PBIsFaceLandmarksPlausible(&g) &&
            !PBIsFaceLandmarksPlausible(&inverted) &&
            !PBIsFaceLandmarksPlausible(&collapsed),
            "vision.landmark_plausibility_rejects_inverted_and_collapsed",
            [NSString stringWithFormat:@"upright=%d inverted=%d collapsed=%d",
             PBIsFaceLandmarksPlausible(&g),
             PBIsFaceLandmarksPlausible(&inverted),
             PBIsFaceLandmarksPlausible(&collapsed)]);
}

static void PBTestBeautyAlgorithms(PBMetalRenderer *renderer, id<MTLDevice> device) {
    const size_t w = 256, h = 256;
    const size_t bpr = w * 4;
    IOSurfaceRef srcSurf = PBCreateTestIOSurface(w, h, kCVPixelFormatType_32BGRA, 4);
    IOSurfaceRef dstSurf = PBCreateTestIOSurface(w, h, kCVPixelFormatType_32BGRA, 4);
    MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                    width:w height:h mipmapped:NO];
    desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    id<MTLTexture> inTex = [device newTextureWithDescriptor:desc iosurface:srcSurf plane:0];
    id<MTLTexture> outTex = [device newTextureWithDescriptor:desc iosurface:dstSurf plane:0];

    // Synthesize portrait test buffer (BGRA):
    // - Warm skin fill everywhere inside face bbox
    // - Background vertical black stripe at x=12 (must stay straight after warp!)
    // - High-frequency pore checkerboard variation inside face
    // - Under-eye 卧蚕 strip (y: 0.44..0.4475 => row 113..114) = healthy skin
    // - Under-eye dark circle (y: 0.455..0.475 => row 116..122, x: 0.38..0.45 => col 97..115) = darker bluish
    // - Teeth (innerLips left half col 115..127, row 170..180) = yellowish white
    // - Tongue (innerLips right half col 129..140, row 170..180) = red/pink
    uint8_t *src = calloc(h, bpr);
    for (size_t y = 0; y < h; y++) {
        for (size_t x = 0; x < w; x++) {
            float u = (x + 0.5f) / (float)w;
            float v = (y + 0.5f) / (float)h;
            uint8_t r = 212, g = 166, b = 138; // Healthy warm skin

            // High-frequency pore pattern (+/- 6)
            int pore = ((x + y) % 2 == 0) ? 6 : -6;
            r = (uint8_t)fmax(0, fmin(255, r + pore));
            g = (uint8_t)fmax(0, fmin(255, g + pore));
            b = (uint8_t)fmax(0, fmin(255, b + pore));

            // Background vertical line far left (x=12)
            if (x == 12) { r = 20; g = 20; b = 20; }

            // Under-eye dark circle (anatomical tear-trough zone below 0.32 * eyeScale 卧蚕 guard)
            if (u >= 0.38f && u <= 0.45f && v >= 0.470f && v <= 0.515f) {
                r = 128; g = 104; b = 118; // Dark purplish tear trough
                r = (uint8_t)fmax(0, fmin(255, r + pore));
                g = (uint8_t)fmax(0, fmin(255, g + pore));
                b = (uint8_t)fmax(0, fmin(255, b + pore));
            }

            // Inside mouth: left = yellowish tooth, right = red/pink tongue
            if (v >= 0.665f && v <= 0.705f && u >= 0.45f && u <= 0.55f) {
                if (u < 0.50f) {
                    r = 228; g = 218; b = 178; // Ivory/yellowish tooth
                } else {
                    r = 210; g = 88; b = 96;   // Red/pink tongue
                }
            }

            size_t idx = y * bpr + x * 4;
            src[idx + 0] = b;
            src[idx + 1] = g;
            src[idx + 2] = r;
            src[idx + 3] = 255;
        }
    }
    [inTex replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:src bytesPerRow:bpr];

    uint8_t *out = calloc(h, bpr);
    PBFaceData face = PBMakeRealisticFace();
    NSError *err = nil;

    // A. Pure passthrough (all 0, debug 0) must be bit-exact
    PBBeautyParams p = PBBeautyParamsDefault();
    BOOL ok = [renderer renderFromTexture:inTex toTexture:outTex deviceRegistryID:device.registryID params:p face:&face error:&err];
    [outTex getBytes:out bytesPerRow:bpr fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    PBCheck(ok && memcmp(src, out, h * bpr) == 0, "algo.passthrough_bit_exact", err.localizedDescription);

    // B. 磨皮 reduces high-frequency ripple while preserving natural texture (not zero!)
    p = PBBeautyParamsDefault();
    p.skinSmooth = 100.0f;
    ok = [renderer renderFromTexture:inTex toTexture:outTex deviceRegistryID:device.registryID params:p face:&face error:&err];
    [outTex getBytes:out bytesPerRow:bpr fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    int diffIn = abs((int)src[(140 * w + 100) * 4 + 2] - (int)src[(140 * w + 101) * 4 + 2]);
    int diffOut = abs((int)out[(140 * w + 100) * 4 + 2] - (int)out[(140 * w + 101) * 4 + 2]);
    PBCheck(ok && diffOut < diffIn && diffOut >= 2, "algo.skin_smooth_preserves_pores",
            [NSString stringWithFormat:@"diffIn=%d diffOut=%d", diffIn, diffOut]);
    PBCheck(ok && diffOut <= diffIn * 0.40, "algo.skin_smooth_strong_at_100",
            [NSString stringWithFormat:@"diffIn=%d diffOut=%d (expect <= %.1f)", diffIn, diffOut, diffIn * 0.40]);

    // C. 祛黑眼圈: lifts dark tear trough, preserves 卧蚕 (row 113), keeps high-freq texture
    p = PBBeautyParamsDefault();
    p.darkCircle = 100.0f;
    ok = [renderer renderFromTexture:inTex toTexture:outTex deviceRegistryID:device.registryID params:p face:&face error:&err];
    [outTex getBytes:out bytesPerRow:bpr fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    size_t dcIdxPrev = (124 * w + 105) * 4;
    size_t dcIdx = (124 * w + 106) * 4;
    size_t dcIdxNext = (124 * w + 107) * 4;
    float lIn = 0.299f * src[dcIdx+2] + 0.587f * src[dcIdx+1] + 0.114f * src[dcIdx+0];
    float lOut = 0.299f * out[dcIdx+2] + 0.587f * out[dcIdx+1] + 0.114f * out[dcIdx+0];
    float dcHfIn = fabsf((float)src[dcIdx+2] - 0.5f * ((float)src[dcIdxPrev+2] + (float)src[dcIdxNext+2]));
    float dcHfOut = fabsf((float)out[dcIdx+2] - 0.5f * ((float)out[dcIdxPrev+2] + (float)out[dcIdxNext+2]));
    // 卧蚕 row 113 (v = 0.443, within 0.32 * eyeScale below 0.44) must stay unchanged
    size_t wocanIdx = (113 * w + 106) * 4;
    int wocanDelta = abs((int)out[wocanIdx+2] - (int)src[wocanIdx+2]);
    PBCheck(ok && lOut > lIn + 18.0f, "algo.dark_circle_lifts_trough",
            [NSString stringWithFormat:@"lIn=%.1f lOut=%.1f", lIn, lOut]);
    PBCheck(dcHfOut >= dcHfIn * 0.80f, "algo.dark_circle_preserves_hf_texture",
            [NSString stringWithFormat:@"hfIn=%.1f hfOut=%.1f", dcHfIn, dcHfOut]);
    PBCheck(wocanDelta <= 1, "algo.dark_circle_protects_wocan",
            [NSString stringWithFormat:@"wocanDelta=%d", wocanDelta]);
    // Healthy skin pixel inside right-eye dark-circle crescent (deficit == 0) must stay untouched
    size_t healthyDcIdx = (124 * w + 150) * 4;
    int healthyDcDelta = abs((int)out[healthyDcIdx+2] - (int)src[healthyDcIdx+2]);
    PBCheck(healthyDcDelta <= 1, "algo.dark_circle_zero_change_on_healthy_skin",
            [NSString stringWithFormat:@"healthyDcDelta=%d", healthyDcDelta]);

    // D. 白牙: whitens yellowish tooth pixel, does NOT whiten red/pink tongue
    p = PBBeautyParamsDefault();
    p.teethWhiten = 100.0f;
    ok = [renderer renderFromTexture:inTex toTexture:outTex deviceRegistryID:device.registryID params:p face:&face error:&err];
    [outTex getBytes:out bytesPerRow:bpr fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    size_t toothIdx = (175 * w + 120) * 4;
    size_t tongueIdx = (175 * w + 136) * 4;
    int toothBlueLift = (int)out[toothIdx+0] - (int)src[toothIdx+0];
    int tongueDelta = abs((int)out[tongueIdx+2] - (int)src[tongueIdx+2]) + abs((int)out[tongueIdx+0] - (int)src[tongueIdx+0]);
    PBCheck(ok && toothBlueLift > 16, "algo.teeth_whiten_reduces_yellow",
            [NSString stringWithFormat:@"toothB: %u -> %u", src[toothIdx+0], out[toothIdx+0]]);
    PBCheck(tongueDelta <= 2, "algo.teeth_whiten_excludes_red_tongue",
            [NSString stringWithFormat:@"tongueDelta=%d", tongueDelta]);
    BOOL yellowToothNoCast = (out[toothIdx+0] <= out[toothIdx+2] + 3) && (out[toothIdx+0] <= out[toothIdx+1] + 3);
    // Also verify neutral grey-white teeth (165, 165, 165) stay neutral when brightened at 100
    for (size_t y = 170; y <= 180; y++) {
        for (size_t x = 115; x <= 127; x++) {
            size_t idx = y * bpr + x * 4;
            src[idx + 0] = 165; src[idx + 1] = 165; src[idx + 2] = 165; src[idx + 3] = 255;
        }
    }
    [inTex replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:src bytesPerRow:bpr];
    ok = [renderer renderFromTexture:inTex toTexture:outTex deviceRegistryID:device.registryID params:p face:&face error:&err];
    [outTex getBytes:out bytesPerRow:bpr fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    BOOL neutralToothNoCast = ok && (out[toothIdx+0] > 170) &&
                              (out[toothIdx+0] <= out[toothIdx+2] + 3) &&
                              (out[toothIdx+0] <= out[toothIdx+1] + 3);
    PBCheck(yellowToothNoCast && neutralToothNoCast, "algo.teeth_whiten_no_blue_purple_cast",
            [NSString stringWithFormat:@"yellowOk=%d neutral=(R=%u,G=%u,B=%u)",
             yellowToothNoCast, out[toothIdx+2], out[toothIdx+1], out[toothIdx+0]]);
    // Restore original yellowish teeth for subsequent tests
    for (size_t y = 170; y <= 180; y++) {
        for (size_t x = 115; x <= 127; x++) {
            size_t idx = y * bpr + x * 4;
            src[idx + 0] = 178; src[idx + 1] = 218; src[idx + 2] = 228; src[idx + 3] = 255;
        }
    }
    [inTex replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:src bytesPerRow:bpr];

    // E. 美白: lifts skin luminance without clipping
    p = PBBeautyParamsDefault();
    p.whitening = 100.0f;
    ok = [renderer renderFromTexture:inTex toTexture:outTex deviceRegistryID:device.registryID params:p face:&face error:&err];
    [outTex getBytes:out bytesPerRow:bpr fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    size_t cheekIdx = (140 * w + 100) * 4;
    float wIn = 0.299f * src[cheekIdx+2] + 0.587f * src[cheekIdx+1] + 0.114f * src[cheekIdx+0];
    float wOut = 0.299f * out[cheekIdx+2] + 0.587f * out[cheekIdx+1] + 0.114f * out[cheekIdx+0];
    PBCheck(ok && wOut > wIn + 10.0f, "algo.whitening_lifts_skin",
            [NSString stringWithFormat:@"wIn=%.1f wOut=%.1f", wIn, wOut]);

    // F. Warp + straight background guard (x=12 stripe untouched!)
    p = PBBeautyParamsDefault();
    p.smoothContour = 100.0f;
    p.slimFace = 100.0f;
    p.vFace = 100.0f;
    p.bigEye = 100.0f;
    ok = [renderer renderFromTexture:inTex toTexture:outTex deviceRegistryID:device.registryID params:p face:&face error:&err];
    [outTex getBytes:out bytesPerRow:bpr fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    int bgDiff = abs((int)out[(128 * w + 12) * 4 + 2] - (int)src[(128 * w + 12) * 4 + 2]);
    PBCheck(ok && bgDiff == 0, "algo.warp_keeps_background_straight",
            [NSString stringWithFormat:@"bgDiff=%d", bgDiff]);

    // F2. Neural person matte locks background pixel strictly at 0 even next to cheek at 100%
    uint8_t *matte = calloc(w * h, 1);
    for (size_t y = 0; y < h; y++) {
        for (size_t x = 0; x < w; x++) {
            float u = (x + 0.5f) / (float)w;
            float v = (y + 0.5f) / (float)h;
            // Person silhouette inside x in [0.30, 0.70], y in [0.22, 0.85]
            if (u >= 0.30f && u <= 0.70f && v >= 0.22f && v <= 0.85f) {
                matte[y * w + x] = 255u;
            }
        }
    }
    // Paint a crisp vertical marker just outside the cheek (x=62 -> u=0.244)
    for (size_t y = 90; y < 190; y++) {
        src[(y * w + 62) * 4 + 0] = 10;
        src[(y * w + 62) * 4 + 1] = 240;
        src[(y * w + 62) * 4 + 2] = 10;
    }
    [inTex replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:src bytesPerRow:bpr];
    p = PBBeautyParamsDefault();
    p.smoothContour = 100.0f; p.slimFace = 100.0f; p.vFace = 100.0f;
    ok = [renderer renderFromTexture:inTex toTexture:outTex deviceRegistryID:device.registryID
                              params:p face:&face personMatteBytes:matte matteWidth:w matteHeight:h error:&err];
    [outTex getBytes:out bytesPerRow:bpr fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    int nearBgDiff = abs((int)out[(140 * w + 62) * 4 + 1] - (int)src[(140 * w + 62) * 4 + 1]);
    PBCheck(ok && nearBgDiff == 0, "algo.person_matte_locks_background_at_100",
            [NSString stringWithFormat:@"nearBgDiff=%d", nearBgDiff]);

    // F2b. Strict non-dilating edge: marker just 6px outside matte (x=70, inside fullHeadSD feather) stays 0
    for (size_t y = 90; y < 190; y++) {
        src[(y * w + 70) * 4 + 0] = 240;
        src[(y * w + 70) * 4 + 1] = 10;
        src[(y * w + 70) * 4 + 2] = 240;
    }
    [inTex replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:src bytesPerRow:bpr];
    p = PBBeautyParamsDefault();
    p.slimFace = 100.0f; p.smallFace = 100.0f; p.hairline = 50.0f;
    ok = [renderer renderFromTexture:inTex toTexture:outTex deviceRegistryID:device.registryID
                              params:p face:&face personMatteBytes:matte matteWidth:w matteHeight:h error:&err];
    [outTex getBytes:out bytesPerRow:bpr fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    int nearEdgeBgDiff = abs((int)out[(140 * w + 70) * 4 + 0] - (int)src[(140 * w + 70) * 4 + 0])
                       + abs((int)out[(140 * w + 70) * 4 + 2] - (int)src[(140 * w + 70) * 4 + 2]);
    PBCheck(ok && nearEdgeBgDiff == 0, "algo.person_matte_strict_zero_bleed_near_edge",
            [NSString stringWithFormat:@"nearEdgeBgDiff=%d", nearEdgeBgDiff]);

    // F2c. Crown reverse-sampling guard: bright green background stripe 2px above matte top (y=54, matte starts at row 56)
    // must NOT be pulled downward onto foreground hair-crown rows (y=58..60)
    for (size_t x = 90; x < 166; x++) {
        src[(54 * w + x) * 4 + 0] = 0;
        src[(54 * w + x) * 4 + 1] = 255;
        src[(54 * w + x) * 4 + 2] = 0;
    }
    [inTex replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:src bytesPerRow:bpr];
    p = PBBeautyParamsDefault();
    p.smallFace = 100.0f; p.hairline = 50.0f; p.upperCourt = 50.0f;
    ok = [renderer renderFromTexture:inTex toTexture:outTex deviceRegistryID:device.registryID
                              params:p face:&face personMatteBytes:matte matteWidth:w matteHeight:h error:&err];
    [outTex getBytes:out bytesPerRow:bpr fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    int bgGrab = 0;
    for (size_t y = 58; y <= 60; y++) {
        size_t idx = (y * w + 128) * 4;
        int dg = (int)out[idx + 1] - (int)src[idx + 1];
        if (dg > 8) bgGrab += dg;
    }
    PBCheck(ok && bgGrab == 0, "algo.person_matte_no_reverse_bg_grab",
            [NSString stringWithFormat:@"bgGrab=%d", bgGrab]);
    free(matte);

    // F2d. Symmetric jawline protection with asymmetric collar matte:
    // Left jaw has matte=0 immediately outside contour (background gap); right jaw has matte=255 (dark collar).
    // Both left and right jawline skin pixels just inside contour must warp symmetrically!
    uint8_t *asymMatte = calloc(w * h, 1);
    for (size_t y = 0; y < h; y++) {
        for (size_t x = 0; x < w; x++) {
            float u = (x + 0.5f) / (float)w;
            float v = (y + 0.5f) / (float)h;
            // Left side ends tightly near x=0.40 (background gap), right side extends wide to x=0.80 (collar)
            if (u >= 0.40f && u <= 0.80f && v >= 0.22f && v <= 0.85f) {
                asymMatte[y * w + x] = 255u;
            }
        }
    }
    // Paint symmetric vertical marker stripes just inside left & right jawline (row 176 -> v=0.69; contour at x=0.38 & 0.62)
    // Put stripes at x=101 (u=0.396, matte=0!) and x=155 (u=0.607, matte=255!)
    uint8_t *jawSrc = calloc(h, bpr);
    memcpy(jawSrc, src, h * bpr);
    for (size_t y = 160; y < 190; y++) {
        jawSrc[(y * w + 101) * 4 + 0] = 0; jawSrc[(y * w + 101) * 4 + 1] = 255; jawSrc[(y * w + 101) * 4 + 2] = 0;
        jawSrc[(y * w + 155) * 4 + 0] = 0; jawSrc[(y * w + 155) * 4 + 1] = 255; jawSrc[(y * w + 155) * 4 + 2] = 0;
        // Background marker outside left jaw at x=80 (u=0.314, matte=0 & outside faceContour)
        jawSrc[(y * w + 80) * 4 + 0] = 255; jawSrc[(y * w + 80) * 4 + 1] = 0; jawSrc[(y * w + 80) * 4 + 2] = 255;
    }
    [inTex replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:jawSrc bytesPerRow:bpr];
    p = PBBeautyParamsDefault();
    p.slimFace = 80.0f; p.jawline = 80.0f;
    ok = [renderer renderFromTexture:inTex toTexture:outTex deviceRegistryID:device.registryID
                              params:p face:&face personMatteBytes:asymMatte matteWidth:w matteHeight:h error:&err];
    [outTex getBytes:out bytesPerRow:bpr fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    int leftJawDiff = 0, rightJawDiff = 0;
    for (size_t dx = 0; dx < 8; dx++) {
        size_t lIdx = (176 * w + (98 + dx)) * 4;
        size_t rIdx = (176 * w + (158 - dx)) * 4;
        leftJawDiff  += abs((int)out[lIdx + 1] - (int)jawSrc[lIdx + 1]);
        rightJawDiff += abs((int)out[rIdx + 1] - (int)jawSrc[rIdx + 1]);
    }
    int leftBgOut = abs((int)out[(176 * w + 80) * 4 + 0] - (int)jawSrc[(176 * w + 80) * 4 + 0]);
    BOOL symOK = ok && leftJawDiff > 120 && rightJawDiff > 120 &&
                 abs(leftJawDiff - rightJawDiff) <= (int)(0.25f * MAX(leftJawDiff, rightJawDiff)) &&
                 leftBgOut == 0;
    PBCheck(symOK, "algo.jawline_symmetric_with_asymmetric_collar",
            [NSString stringWithFormat:@"leftJaw=%d rightJaw=%d leftBgOut=%d", leftJawDiff, rightJawDiff, leftBgOut]);
    free(jawSrc);
    free(asymMatte);

    // F2c. Mouth-opening stabilization keeps mid-cheek & below-chin neck stable across speech
    {
        uint8_t *mSrc = calloc(h, bpr);
        memcpy(mSrc, src, h * bpr);
        for (size_t x = 96; x <= 160; x++) {
            // Mid-cheek horizontal marker (y = 148) and below-chin neck marker (y = 226, below open chin y=217)
            mSrc[(148 * w + x) * 4 + 0] = 20;  mSrc[(148 * w + x) * 4 + 1] = 240; mSrc[(148 * w + x) * 4 + 2] = 20;
            mSrc[(226 * w + x) * 4 + 0] = 250; mSrc[(226 * w + x) * 4 + 1] = 240; mSrc[(226 * w + x) * 4 + 2] = 20;
        }
        [inTex replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:mSrc bytesPerRow:bpr];

        PBFaceData fClosed = face;
        fClosed.innerLips[1].y = 0.680f;
        fClosed.innerLips[3].y = 0.690f;
        fClosed.faceContour[8].y = 0.80f;
        fClosed.boundingBoxUV.w = 0.82f;
        PBComputeDerivedFaceGeometry(&fClosed);

        PBFaceData fOpen = face;
        fOpen.innerLips[1].y = 0.650f;
        fOpen.innerLips[3].y = 0.740f;
        fOpen.faceContour[8].y = 0.848f;
        fOpen.boundingBoxUV.w = 0.868f;
        PBComputeDerivedFaceGeometry(&fOpen);

        p = PBBeautyParamsDefault();
        p.smallFace = 32.0f; p.slimFace = 33.0f; p.jawline = 30.0f;
        p.shortFace = 13.0f; p.midCourt = 39.0f; p.lowerCourt = 10.0f;
        p.maskFeather = 55.0f;

        uint8_t *outClosed = calloc(h, bpr);
        BOOL okC = [renderer renderFromTexture:inTex toTexture:outTex deviceRegistryID:device.registryID
                                        params:p face:&fClosed error:&err];
        [outTex getBytes:outClosed bytesPerRow:bpr fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
        BOOL okO = [renderer renderFromTexture:inTex toTexture:outTex deviceRegistryID:device.registryID
                                        params:p face:&fOpen error:&err];
        [outTex getBytes:out bytesPerRow:bpr fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];

        double cheekDiff = 0.0, neckDiff = 0.0;
        int nPx = 0;
        for (size_t x = 100; x <= 156; x++) {
            for (size_t y = 146; y <= 150; y++) {
                size_t i = (y * w + x) * 4;
                cheekDiff += (abs((int)out[i] - (int)outClosed[i]) +
                              abs((int)out[i+1] - (int)outClosed[i+1]) +
                              abs((int)out[i+2] - (int)outClosed[i+2])) / 3.0;
            }
            for (size_t y = 224; y <= 228; y++) {
                size_t i = (y * w + x) * 4;
                neckDiff += (abs((int)out[i] - (int)outClosed[i]) +
                             abs((int)out[i+1] - (int)outClosed[i+1]) +
                             abs((int)out[i+2] - (int)outClosed[i+2])) / 3.0;
            }
            nPx += 5;
        }
        cheekDiff /= nPx;
        neckDiff /= nPx;
        PBCheck(okC && okO && cheekDiff < 0.5 && neckDiff < 12.0,
                "algo.mouth_open_neck_stability",
                [NSString stringWithFormat:@"cheekDiff=%.2f (<0.5) neckDiff=%.2f (<12.0)", cheekDiff, neckDiff]);
        free(outClosed);
        free(mSrc);
    }

    [inTex replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:src bytesPerRow:bpr];

    // F3. Bidirectional 遮罩扩展 (-80 shrink vs +80 expand) changes warp coverage near outer cheek
    // Paint a sharp vertical stripe at x=82 (u=0.322, just inside outer left cheek contour)
    for (size_t y = 100; y < 175; y++) {
        src[(y * w + 82) * 4 + 0] = 240;
        src[(y * w + 82) * 4 + 1] = 240;
        src[(y * w + 82) * 4 + 2] = 10;
    }
    [inTex replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:src bytesPerRow:bpr];
    uint8_t *outShrink = calloc(h, bpr);
    p = PBBeautyParamsDefault();
    p.slimFace = 100.0f; p.maskFeather = 20.0f; p.maskExpand = -80.0f;
    [renderer renderFromTexture:inTex toTexture:outTex deviceRegistryID:device.registryID params:p face:&face error:&err];
    [outTex getBytes:outShrink bytesPerRow:bpr fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    p.maskExpand = 80.0f;
    [renderer renderFromTexture:inTex toTexture:outTex deviceRegistryID:device.registryID params:p face:&face error:&err];
    [outTex getBytes:out bytesPerRow:bpr fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    long diffShrink = 0, diffExpand = 0;
    for (size_t x = 75; x <= 90; x++) {
        size_t idx = (135 * w + x) * 4;
        diffShrink += abs((int)outShrink[idx] - (int)src[idx]);
        diffExpand += abs((int)out[idx] - (int)src[idx]);
    }
    PBCheck(diffExpand > diffShrink + 200, "algo.mask_expand_shrinks_and_expands",
            [NSString stringWithFormat:@"diffShrink=%ld diffExpand=%ld", diffShrink, diffExpand]);
    free(outShrink);

    // F4. Vertical shortFace + three-court proportions shift chin up & forehead down cleanly
    // Paint horizontal marker lines at chin (row 200, v=0.78) and forehead (row 68, v=0.265)
    for (size_t x = 112; x <= 144; x++) {
        src[(200 * w + x) * 4 + 0] = 20;  src[(200 * w + x) * 4 + 1] = 20;  src[(200 * w + x) * 4 + 2] = 250;
        src[(68  * w + x) * 4 + 0] = 250; src[(68  * w + x) * 4 + 1] = 20;  src[(68  * w + x) * 4 + 2] = 20;
    }
    [inTex replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:src bytesPerRow:bpr];
    p = PBBeautyParamsDefault();
    p.shortFace = 100.0f; p.midCourt = 50.0f; p.lowerCourt = 50.0f;
    ok = [renderer renderFromTexture:inTex toTexture:outTex deviceRegistryID:device.registryID params:p face:&face error:&err];
    [outTex getBytes:out bytesPerRow:bpr fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    // Find row of max red channel (chin marker) near center x=128
    size_t chinRowAfter = 0; int maxR = -1;
    for (size_t y = 180; y <= 212; y++) {
        int rv = (int)out[(y * w + 128) * 4 + 2];
        if (rv > maxR) { maxR = rv; chinRowAfter = y; }
    }
    int bgVertDiff = abs((int)out[(128 * w + 12) * 4 + 2] - (int)src[(128 * w + 12) * 4 + 2]);
    // Check forehead marker (row 68) did NOT move down during lower-face shortening
    int fhStayBlue = (int)out[(68 * w + 128) * 4 + 0];

    p = PBBeautyParamsDefault();
    p.upperCourt = 50.0f; p.hairline = 50.0f;
    [renderer renderFromTexture:inTex toTexture:outTex deviceRegistryID:device.registryID params:p face:&face error:&err];
    [outTex getBytes:out bytesPerRow:bpr fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    size_t fhRowAfter = 0; int maxB = -1;
    for (size_t y = 58; y <= 84; y++) {
        int bv = (int)out[(y * w + 128) * 4 + 0];
        if (bv > maxB) { maxB = bv; fhRowAfter = y; }
    }
    int chinStayRed = (int)out[(200 * w + 128) * 4 + 2];
    PBCheck(ok && chinRowAfter < 200 && bgVertDiff == 0 && fhStayBlue > 220 &&
            fhRowAfter > 68 && chinStayRed > 220,
            "algo.vertical_short_face_and_three_courts",
            [NSString stringWithFormat:@"chinRow=%zu (expect <200) fhRow=%zu (expect >68) bg=%d fhStayB=%d chinStayR=%d",
             chinRowAfter, fhRowAfter, bgVertDiff, fhStayBlue, chinStayRed]);

    // G. Debug Mode 1 (landmarks + smoothed contour) & Mode 2 (live mask heatmap) & Mode 3 (warp mask view)
    p = PBBeautyParamsDefault();
    p.debugView = PBDebugViewLandmarks;
    ok = [renderer renderFromTexture:inTex toTexture:outTex deviceRegistryID:device.registryID params:p face:&face error:&err];
    [outTex getBytes:out bytesPerRow:bpr fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    uint8_t *b1 = &out[(24 * w + 24) * 4];
    PBCheck(ok && b1[1] > 180 && b1[2] < 40, "debug.mode1_green_badge", @"Expected green badge");

    p.debugView = PBDebugViewMaskHeatmap;
    ok = [renderer renderFromTexture:inTex toTexture:outTex deviceRegistryID:device.registryID params:p face:&face error:&err];
    [outTex getBytes:out bytesPerRow:bpr fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    uint8_t *b2 = &out[(24 * w + 24) * 4];
    uint8_t *dcHeat = &out[(124 * w + 106) * 4];
    // Dark-circle crescent should show cyan tint (B/G raised relative to unmasked skin)
    PBCheck(ok && b2[2] > 200 && b2[1] > 130 && dcHeat[0] > src[dcIdx+0] + 60,
            "debug.mode2_live_dark_circle_cyan",
            [NSString stringWithFormat:@"dcHeat B=%u G=%u R=%u (src B=%u)", dcHeat[0], dcHeat[1], dcHeat[2], src[dcIdx+0]]);

    p = PBBeautyParamsDefault();
    p.debugView = PBDebugViewWarpMask;
    ok = [renderer renderFromTexture:inTex toTexture:outTex deviceRegistryID:device.registryID params:p face:&face error:&err];
    [outTex getBytes:out bytesPerRow:bpr fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    uint8_t *b3 = &out[(24 * w + 24) * 4];
    uint8_t *insideFacePx = &out[(140 * w + 128) * 4];
    uint8_t *outsideBgPx = &out[(140 * w + 12) * 4];
    // Cyan-teal status badge (G > 200, B > 150, R < 40) + inside face brighter/greener than dimmed exterior
    PBCheck(ok && b3[1] > 200 && b3[0] > 150 && b3[2] < 40 && insideFacePx[1] > outsideBgPx[1] + 80,
            "debug.mode3_warp_mask_view",
            [NSString stringWithFormat:@"badge=(%u,%u,%u) inG=%u outG=%u", b3[2], b3[1], b3[0], insideFacePx[1], outsideBgPx[1]]);

    // H. Vision execution on both BGRA8 & RGBA16Float IOSurfaces
    PBVisionFaceAnalyzer *analyzer = [[PBVisionFaceAnalyzer alloc] init];
    NSError *vErr = nil;
    PBFaceData detBGRA = [analyzer analyzeIOSurface:srcSurf atTime:kCMTimeZero enableStabilization:YES error:&vErr];
    PBCheck(vErr == nil && detBGRA.hasFace == 0, "vision.bgra8_clean", vErr.localizedDescription);

    IOSurfaceRef f16Src = PBCreateTestIOSurface(256, 256, kCVPixelFormatType_64RGBAHalf, 8);
    IOSurfaceRef f16Dst = PBCreateTestIOSurface(256, 256, kCVPixelFormatType_64RGBAHalf, 8);
    MTLTextureDescriptor *f16Desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                                       width:256 height:256 mipmapped:NO];
    f16Desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    id<MTLTexture> f16In = [device newTextureWithDescriptor:f16Desc iosurface:f16Src plane:0];
    id<MTLTexture> f16Out = [device newTextureWithDescriptor:f16Desc iosurface:f16Dst plane:0];
    p = PBBeautyParamsDefault();
    p.skinSmooth = 80.0f; p.darkCircle = 60.0f; p.slimFace = 40.0f; p.bigEye = 30.0f;
    BOOL okF16 = [renderer renderFromTexture:f16In toTexture:f16Out deviceRegistryID:device.registryID params:p face:&face error:&err];
    PBCheck(okF16, "metal.rgba16float_multipass_render", err.localizedDescription);
    PBFaceData detF16 = [analyzer analyzeIOSurface:f16Src atTime:kCMTimeZero enableStabilization:YES error:&vErr];
    PBCheck(vErr == nil && detF16.hasFace == 0, "vision.rgba16float_clean", vErr.localizedDescription);

    free(src); free(out);
    CFRelease(srcSurf); CFRelease(dstSurf);
    CFRelease(f16Src); CFRelease(f16Dst);
}

static id<MTLTexture> PBCreateSharedRGBA8Texture(id<MTLDevice> device, NSUInteger w, NSUInteger h, const uint8_t * _Nullable data) {
    MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                    width:w height:h mipmapped:NO];
    desc.storageMode = MTLStorageModeShared;
    desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    id<MTLTexture> tex = [device newTextureWithDescriptor:desc];
    if (tex && data) {
        [tex replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:data bytesPerRow:w * 4];
    }
    return tex;
}

static void PBTestTileMapping(PBMetalRenderer *renderer, id<MTLDevice> device) {
    NSError *err = nil;
    PBFaceData noFace;
    memset(&noFace, 0, sizeof(noFace));
    PBBeautyParams passParams = PBBeautyParamsDefault();
    PBBeautyParams compParams = PBBeautyParamsDefault();
    compParams.skinSmooth = 60.0f;

    // 1. Padded destination: src=128x128, dst=138x138, offset=(-5, -5)
    {
        const NSUInteger sw = 128, sh = 128, dw = 138, dh = 138;
        uint8_t *sbuf = (uint8_t *)calloc(sw * sh * 4, 1);
        uint8_t *dbuf = (uint8_t *)calloc(dw * dh * 4, 1);
        for (NSUInteger y = 0; y < sh; y++) {
            for (NSUInteger x = 0; x < sw; x++) {
                size_t i = (y * sw + x) * 4;
                sbuf[i + 0] = (uint8_t)(x * 2);
                sbuf[i + 1] = (uint8_t)(y * 2);
                sbuf[i + 2] = 180;
                sbuf[i + 3] = 255;
            }
        }
        id<MTLTexture> srcTex = PBCreateSharedRGBA8Texture(device, sw, sh, sbuf);
        id<MTLTexture> dstTex = PBCreateSharedRGBA8Texture(device, dw, dh, NULL);
        PBTextureMapping m;
        m.dstOriginUV = simd_make_float2(-5.0f / (float)sw, -5.0f / (float)sh);
        m.dstStepU = simd_make_float2(1.0f / (float)sw, 0.0f);
        m.dstStepV = simd_make_float2(0.0f, 1.0f / (float)sh);

        for (int mode = 0; mode < 2; mode++) {
            PBBeautyParams mp = (mode == 0) ? passParams : compParams;
            memset(dbuf, 0xAA, dw * dh * 4);
            [dstTex replaceRegion:MTLRegionMake2D(0, 0, dw, dh) mipmapLevel:0 withBytes:dbuf bytesPerRow:dw * 4];
            BOOL ok = [renderer renderFromTexture:srcTex toTexture:dstTex deviceRegistryID:device.registryID
                                           params:mp face:&noFace personMatteBytes:NULL matteWidth:0 matteHeight:0
                                          mapping:m error:&err];
            [dstTex getBytes:dbuf bytesPerRow:dw * 4 fromRegion:MTLRegionMake2D(0, 0, dw, dh) mipmapLevel:0];
            const uint8_t *pTL = dbuf + (5 * dw + 5) * 4;
            const uint8_t *pBR = dbuf + (132 * dw + 132) * 4;
            const uint8_t *bTL = dbuf + (2 * dw + 2) * 4;
            const uint8_t *bBR = dbuf + (135 * dw + 135) * 4;
            BOOL good = ok &&
                        pTL[0] <= 2 && pTL[1] <= 2 && abs((int)pTL[2] - 180) <= 2 && pTL[3] == 255 &&
                        abs((int)pBR[0] - 254) <= 2 && abs((int)pBR[1] - 254) <= 2 && abs((int)pBR[2] - 180) <= 2 && pBR[3] == 255 &&
                        bTL[0] == 0 && bTL[1] == 0 && bTL[2] == 0 && bTL[3] == 0 &&
                        bBR[0] == 0 && bBR[1] == 0 && bBR[2] == 0 && bBR[3] == 0;
            PBCheck(good, mode == 0 ? "tile.padded_dst_passthrough" : "tile.padded_dst_composite",
                    [NSString stringWithFormat:@"pTL=(%u,%u,%u,%u) pBR=(%u,%u,%u,%u) bTL=(%u,%u,%u,%u) bBR=(%u,%u,%u,%u)",
                     pTL[0], pTL[1], pTL[2], pTL[3], pBR[0], pBR[1], pBR[2], pBR[3],
                     bTL[0], bTL[1], bTL[2], bTL[3], bBR[0], bBR[1], bBR[2], bBR[3]]);
        }
        free(sbuf);
        free(dbuf);
    }

    // 2. Sub-tile destination: src=256x144 (red outer TL, green center, blue outer BR), dst=128x72 center crop
    {
        const NSUInteger sw = 256, sh = 144, dw = 128, dh = 72;
        uint8_t *sbuf = (uint8_t *)calloc(sw * sh * 4, 1);
        uint8_t *dbuf = (uint8_t *)calloc(dw * dh * 4, 1);
        for (NSUInteger y = 0; y < sh; y++) {
            for (NSUInteger x = 0; x < sw; x++) {
                size_t i = (y * sw + x) * 4;
                BOOL inCenter = (x >= 64 && x < 192 && y >= 36 && y < 108);
                if (inCenter) {
                    sbuf[i + 0] = 0; sbuf[i + 1] = 255; sbuf[i + 2] = 0; sbuf[i + 3] = 255;
                } else if (x < 128 && y < 72) {
                    sbuf[i + 0] = 255; sbuf[i + 1] = 0; sbuf[i + 2] = 0; sbuf[i + 3] = 255;
                } else {
                    sbuf[i + 0] = 0; sbuf[i + 1] = 0; sbuf[i + 2] = 255; sbuf[i + 3] = 255;
                }
            }
        }
        id<MTLTexture> srcTex = PBCreateSharedRGBA8Texture(device, sw, sh, sbuf);
        id<MTLTexture> dstTex = PBCreateSharedRGBA8Texture(device, dw, dh, NULL);
        PBTextureMapping m;
        m.dstOriginUV = simd_make_float2(64.0f / (float)sw, 36.0f / (float)sh);
        m.dstStepU = simd_make_float2(1.0f / (float)sw, 0.0f);
        m.dstStepV = simd_make_float2(0.0f, 1.0f / (float)sh);

        for (int mode = 0; mode < 2; mode++) {
            PBBeautyParams mp = (mode == 0) ? passParams : compParams;
            BOOL ok = [renderer renderFromTexture:srcTex toTexture:dstTex deviceRegistryID:device.registryID
                                           params:mp face:&noFace personMatteBytes:NULL matteWidth:0 matteHeight:0
                                          mapping:m error:&err];
            [dstTex getBytes:dbuf bytesPerRow:dw * 4 fromRegion:MTLRegionMake2D(0, 0, dw, dh) mipmapLevel:0];
            NSUInteger pts[5][2] = {{2, 2}, {125, 2}, {2, 69}, {125, 69}, {64, 36}};
            BOOL allGreen = ok;
            for (int k = 0; k < 5; k++) {
                const uint8_t *p = dbuf + (pts[k][1] * dw + pts[k][0]) * 4;
                if (!(p[0] <= 2 && p[1] >= 253 && p[2] <= 2 && p[3] == 255)) {
                    allGreen = NO;
                }
            }
            const uint8_t *p0 = dbuf + (2 * dw + 2) * 4;
            PBCheck(allGreen, mode == 0 ? "tile.subtile_center_passthrough" : "tile.subtile_center_composite",
                    [NSString stringWithFormat:@"sample(2,2)=(%u,%u,%u,%u)", p0[0], p0[1], p0[2], p0[3]]);
        }
        free(sbuf);
        free(dbuf);
    }

    // 3. Scaled destination: src=128x72, dst=256x144 (2x upscaled dst, full coverage, zero right/bottom black bars)
    {
        const NSUInteger sw = 128, sh = 72, dw = 256, dh = 144;
        uint8_t *sbuf = (uint8_t *)calloc(sw * sh * 4, 1);
        uint8_t *dbuf = (uint8_t *)calloc(dw * dh * 4, 1);
        for (NSUInteger y = 0; y < sh; y++) {
            for (NSUInteger x = 0; x < sw; x++) {
                size_t i = (y * sw + x) * 4;
                sbuf[i + 0] = (uint8_t)(x * 2);
                sbuf[i + 1] = (uint8_t)(y * 3);
                sbuf[i + 2] = 180;
                sbuf[i + 3] = 255;
            }
        }
        id<MTLTexture> srcTex = PBCreateSharedRGBA8Texture(device, sw, sh, sbuf);
        id<MTLTexture> dstTex = PBCreateSharedRGBA8Texture(device, dw, dh, NULL);
        PBTextureMapping m;
        m.dstOriginUV = simd_make_float2(0.0f, 0.0f);
        m.dstStepU = simd_make_float2(1.0f / (float)dw, 0.0f);
        m.dstStepV = simd_make_float2(0.0f, 1.0f / (float)dh);

        for (int mode = 0; mode < 2; mode++) {
            PBBeautyParams mp = (mode == 0) ? passParams : compParams;
            BOOL ok = [renderer renderFromTexture:srcTex toTexture:dstTex deviceRegistryID:device.registryID
                                           params:mp face:&noFace personMatteBytes:NULL matteWidth:0 matteHeight:0
                                          mapping:m error:&err];
            [dstTex getBytes:dbuf bytesPerRow:dw * 4 fromRegion:MTLRegionMake2D(0, 0, dw, dh) mipmapLevel:0];
            // dst (250, 140) -> center (250.5, 140.5) -> uv=(250.5/256, 140.5/144) -> srcPx=(125.25, 70.25) -> ~(250, 210, 180, 255)
            const uint8_t *pBR = dbuf + (140 * dw + 250) * 4;
            BOOL good = ok &&
                        abs((int)pBR[0] - 250) <= 4 &&
                        abs((int)pBR[1] - 210) <= 5 &&
                        abs((int)pBR[2] - 180) <= 2 &&
                        pBR[3] == 255;
            PBCheck(good, mode == 0 ? "tile.scaled_dst_passthrough" : "tile.scaled_dst_composite",
                    [NSString stringWithFormat:@"dst(250,140)=(%u,%u,%u,%u) expected=(250,210,180,255)",
                     pBR[0], pBR[1], pBR[2], pBR[3]]);
        }
        free(sbuf);
        free(dbuf);
    }

    // 4. Asymmetric FCP TOP_LEFT padding: src=128x72 tile=(0,0,128,72), dst=134x78 tile=(-2,-2,132,76)
    //    (2px top/left pad, 4px bottom/right pad — matches live FCP 13.0.1 1920x1080 -> 1926x1086)
    {
        const NSUInteger sw = 128, sh = 72, dw = 134, dh = 78;
        uint8_t *sbuf = (uint8_t *)calloc(sw * sh * 4, 1);
        uint8_t *dbuf = (uint8_t *)calloc(dw * dh * 4, 1);
        for (NSUInteger y = 0; y < sh; y++) {
            for (NSUInteger x = 0; x < sw; x++) {
                size_t i = (y * sw + x) * 4;
                sbuf[i + 0] = (uint8_t)(x * 2);
                sbuf[i + 1] = (uint8_t)(y * 3);
                sbuf[i + 2] = 180;
                sbuf[i + 3] = 255;
            }
        }
        id<MTLTexture> srcTex = PBCreateSharedRGBA8Texture(device, sw, sh, sbuf);
        id<MTLTexture> dstTex = PBCreateSharedRGBA8Texture(device, dw, dh, NULL);
        // With TOP_LEFT origin, row 0 maps to tile.bottom: (dstB.bottom - srcB.bottom) / srcH = -2 / 72
        PBTextureMapping m;
        m.dstOriginUV = simd_make_float2(-2.0f / (float)sw, -2.0f / (float)sh);
        m.dstStepU = simd_make_float2(1.0f / (float)sw, 0.0f);
        m.dstStepV = simd_make_float2(0.0f, 1.0f / (float)sh);

        for (int mode = 0; mode < 2; mode++) {
            PBBeautyParams mp = (mode == 0) ? passParams : compParams;
            memset(dbuf, 0xAA, dw * dh * 4);
            [dstTex replaceRegion:MTLRegionMake2D(0, 0, dw, dh) mipmapLevel:0 withBytes:dbuf bytesPerRow:dw * 4];
            BOOL ok = [renderer renderFromTexture:srcTex toTexture:dstTex deviceRegistryID:device.registryID
                                           params:mp face:&noFace personMatteBytes:NULL matteWidth:0 matteHeight:0
                                          mapping:m error:&err];
            [dstTex getBytes:dbuf bytesPerRow:dw * 4 fromRegion:MTLRegionMake2D(0, 0, dw, dh) mipmapLevel:0];
            const uint8_t *activeTop = dbuf + (2 * dw + 2) * 4;
            const uint8_t *activeBot = dbuf + (73 * dw + 129) * 4;
            const uint8_t *padTop    = dbuf + (1 * dw + 2) * 4;
            const uint8_t *padBot1   = dbuf + (74 * dw + 2) * 4;
            const uint8_t *padBot2   = dbuf + (77 * dw + 2) * 4;
            BOOL good = ok &&
                        activeTop[0] <= 2 && activeTop[1] <= 2 && abs((int)activeTop[2] - 180) <= 2 && activeTop[3] == 255 &&
                        abs((int)activeBot[0] - 254) <= 2 && abs((int)activeBot[1] - 213) <= 2 && abs((int)activeBot[2] - 180) <= 2 && activeBot[3] == 255 &&
                        padTop[0] == 0 && padTop[1] == 0 && padTop[2] == 0 && padTop[3] == 0 &&
                        padBot1[0] == 0 && padBot1[1] == 0 && padBot1[2] == 0 && padBot1[3] == 0 &&
                        padBot2[0] == 0 && padBot2[1] == 0 && padBot2[2] == 0 && padBot2[3] == 0;
            PBCheck(good, mode == 0 ? "tile.asymmetric_fcp_padding_passthrough" : "tile.asymmetric_fcp_padding_composite",
                    [NSString stringWithFormat:@"top=(%u,%u,%u,%u) bot=(%u,%u,%u,%u) padTop=(%u,%u,%u,%u) padBot=(%u,%u,%u,%u)/(%u,%u,%u,%u)",
                     activeTop[0], activeTop[1], activeTop[2], activeTop[3],
                     activeBot[0], activeBot[1], activeBot[2], activeBot[3],
                     padTop[0], padTop[1], padTop[2], padTop[3],
                     padBot1[0], padBot1[1], padBot1[2], padBot1[3],
                     padBot2[0], padBot2[1], padBot2[2], padBot2[3]]);
        }
        free(sbuf);
        free(dbuf);
    }
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "Usage: %s <path/to/PaoBeauty.metal>\n", argv[0]);
            return 2;
        }
        NSString *shaderPath = [NSString stringWithUTF8String:argv[1]];

        // 1. Plugin metadata & parameter registration
        PBMockHost *host = [[PBMockHost alloc] init];
        PaoBeautyPlugIn *plugin = [[PaoBeautyPlugIn alloc] initWithAPIManager:host];
        NSDictionary *props = nil;
        NSError *err = nil;
        BOOL propOK = [plugin properties:&props error:&err];
        PBCheck(propOK && props.count == 6 &&
                [props[kFxPropertyKey_PixelTransformSupport] integerValue] == 6 &&
                [props[kFxPropertyKey_DesiredProcessingColorInfo] integerValue] == 2,
                "plugin.properties_verified", err.localizedDescription);

        BOOL addOK = [plugin addParametersWithError:&err];
        NSDictionary *expandMeta = host.params[@(PBParamMaskExpand)];
        NSDictionary *featherMeta = host.params[@(PBParamMaskFeather)];
        NSDictionary *narrowMeta = host.params[@(PBParamNarrowFace)];
        NSDictionary *midMeta = host.params[@(PBParamMidCourt)];
        NSDictionary *hairMeta = host.params[@(PBParamHairline)];
        NSDictionary *shortMeta = host.params[@(PBParamShortFace)];
        PBCheck(addOK && host.depth == 0 && host.groups.count == 3 && host.params.count == 25 &&
                host.params[@(PBParamUpdateStatus)] != nil && host.params[@(PBParamCheckUpdate)] != nil &&
                [expandMeta[@"min"] doubleValue] == -100.0 && [expandMeta[@"max"] doubleValue] == 100.0 &&
                [expandMeta[@"default"] doubleValue] == 0.0 && [featherMeta[@"default"] doubleValue] == 55.0 &&
                [narrowMeta[@"min"] doubleValue] == -50.0 && [narrowMeta[@"max"] doubleValue] == 50.0 &&
                [midMeta[@"min"] doubleValue] == -50.0 && [hairMeta[@"max"] doubleValue] == 50.0 &&
                [shortMeta[@"min"] doubleValue] == 0.0 && [shortMeta[@"max"] doubleValue] == 100.0,
                "plugin.3_groups_25_params", err.localizedDescription);

        // 1a. GitHub updater semver compare & JSON parser
        BOOL cmpOK = (PBCompareVersionStrings(@"v1.0.1", @"1.0.0") == NSOrderedDescending) &&
                     (PBCompareVersionStrings(@"v1.10.0", @"v1.2.0") == NSOrderedDescending) &&
                     (PBCompareVersionStrings(@"v1.0.1", @"1.0.1") == NSOrderedSame) &&
                     (PBCompareVersionStrings(@"1.0.0", @"v1.0.1") == NSOrderedAscending);
        NSString *sampleJSON = @"{\"tag_name\":\"v1.0.2\",\"name\":\"PaoBeauty v1.0.2\",\"body\":\"Bug fixes\",\"html_url\":\"https://github.com/lubuxian/PaoBeauty/releases/tag/v1.0.2\"}";
        NSError *parseErr = nil;
        PBReleaseInfo *rel = PBParseGitHubReleaseJSON([sampleJSON dataUsingEncoding:NSUTF8StringEncoding], &parseErr);
        PBCheck(cmpOK && rel != nil && [rel.versionString isEqualToString:@"1.0.2"] &&
                [rel.tarballURL.absoluteString containsString:@"v1.0.2.tar.gz"],
                "updater.semver_compare_and_json_parse", parseErr.localizedDescription);

        // 1b. parameterChanged: must immediately bump stateRevision and invalidate cached pluginState
        NSData *st0 = nil, *st1 = nil, *stReset = nil;
        [plugin pluginState:&st0 atTime:kCMTimeZero quality:0 error:&err];
        host.values[@(PBParamSlimFace)] = @60.0;
        [plugin parameterChanged:PBParamSlimFace atTime:kCMTimeZero error:&err];
        [plugin pluginState:&st1 atTime:kCMTimeZero quality:0 error:&err];
        host.values[@(PBParamSlimFace)] = @0.0;
        [plugin parameterChanged:PBParamSlimFace atTime:kCMTimeZero error:&err];
        [plugin pluginState:&stReset atTime:kCMTimeZero quality:0 error:&err];
        PBBeautyParams p0, p1, pr;
        [st0 getBytes:&p0 length:sizeof(p0)];
        [st1 getBytes:&p1 length:sizeof(p1)];
        [stReset getBytes:&pr length:sizeof(pr)];
        PBCheck(p0.version == PB_PARAMS_VERSION && p1.stateRevision == p0.stateRevision + 1 &&
                pr.stateRevision == p1.stateRevision + 1 && pr.slimFace == 0.0f && ![st0 isEqualToData:stReset],
                "plugin.parameter_changed_bumps_state_revision",
                [NSString stringWithFormat:@"rev %u -> %u -> %u", p0.stateRevision, p1.stateRevision, pr.stateRevision]);

        // 2. 1-Euro Filter & contour geometry tests
        PBTest1EuroAndGeometry();

        // 3. Multi-pass Metal beauty & warp algorithm tests
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        PBCheck(device != nil, "metal.system_device", @"No Metal device");
        if (device) {
            PBMetalRenderer *renderer = [[PBMetalRenderer alloc] init];
            renderer.shaderSourcePathOverride = shaderPath;
            PBTestBeautyAlgorithms(renderer, device);
            PBTestTileMapping(renderer, device);
        }

        printf("\nSummary: %d passed, %d failed\n", gPassed, gFailed);
        return gFailed == 0 ? 0 : 1;
    }
}
