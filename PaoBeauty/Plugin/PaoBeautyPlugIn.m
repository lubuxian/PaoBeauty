#import "PaoBeautyPlugIn.h"
#import "PBFaceAnalyzer.h"
#import "PBVisionFaceAnalyzer.h"
#import "PBMetalRenderer.h"
#import "PBUpdateChecker.h"
#import <AppKit/AppKit.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <os/log.h>
#import <string.h>

static os_log_t PBPluginLog(void) {
    static os_log_t logger;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        logger = os_log_create("com.cosmosfilm.paobeauty", "render");
    });
    return logger;
}

static BOOL PBFail(NSError * _Nullable * _Nullable error, NSInteger code, NSString *message) {
    os_log_error(PBPluginLog(), "%{public}@", message);
    if (error) {
        *error = [NSError errorWithDomain:FxPlugErrorDomain
                                     code:code
                                 userInfo:@{NSLocalizedDescriptionKey: message}];
    }
    return NO;
}

static float PBClampFloat(double v, float lo, float hi) {
    if (!isfinite(v)) return lo;
    if (v < lo) return lo;
    if (v > hi) return hi;
    return (float)v;
}

static FxRect PBValidFxRect(FxRect r, NSUInteger fallbackW, NSUInteger fallbackH) {
    if (r.right > r.left && r.top > r.bottom) {
        return r;
    }
    FxRect out = {0, 0, (int32_t)fallbackW, (int32_t)fallbackH};
    return out;
}

static BOOL PBMatricesNearlyEqual(FxMatrix44 * _Nullable a, FxMatrix44 * _Nullable b) {
    if (a == b) return YES;
    if (!a || !b) return NO;
    FxMatrix44Data *ma = [a matrix];
    FxMatrix44Data *mb = [b matrix];
    if (!ma || !mb) return NO;
    for (int r = 0; r < 4; r++) {
        for (int c = 0; c < 4; c++) {
            if (fabs((*ma)[r][c] - (*mb)[r][c]) > 1e-7) {
                return NO;
            }
        }
    }
    return YES;
}

static BOOL PBShouldUseForwardPixelTransform(FxImageTile *fromTile, FxImageTile *toTile) {
    if (fromTile.scaleX > 1e-5 && toTile.scaleX > 1e-5 &&
        fabs(fromTile.scaleX - toTile.scaleX) > 1e-4 &&
        fromTile.pixelTransform && fromTile.inversePixelTransform &&
        toTile.pixelTransform && toTile.inversePixelTransform) {
        double expectedRatio = toTile.scaleX / fromTile.scaleX;
        CGPoint p0 = CGPointMake(0.0, 0.0);
        CGPoint p1 = CGPointMake(100.0, 0.0);

        CGPoint fwd0 = [toTile.inversePixelTransform transform2DPoint:[fromTile.pixelTransform transform2DPoint:p0]];
        CGPoint fwd1 = [toTile.inversePixelTransform transform2DPoint:[fromTile.pixelTransform transform2DPoint:p1]];
        double fwdRatio = fabs((double)(fwd1.x - fwd0.x)) / 100.0;

        CGPoint rev0 = [toTile.pixelTransform transform2DPoint:[fromTile.inversePixelTransform transform2DPoint:p0]];
        CGPoint rev1 = [toTile.pixelTransform transform2DPoint:[fromTile.inversePixelTransform transform2DPoint:p1]];
        double revRatio = fabs((double)(rev1.x - rev0.x)) / 100.0;

        if (isfinite(fwdRatio) && isfinite(revRatio)) {
            return fabs(fwdRatio - expectedRatio) <= fabs(revRatio - expectedRatio);
        }
    }
    return YES;
}

static CGPoint PBMapPointBetweenTiles(CGPoint fxPt,
                                      FxImageTile *fromTile,
                                      FxImageTile *toTile,
                                      BOOL useForward,
                                      BOOL *okOut) {
    FxMatrix44 *mFrom = useForward ? fromTile.pixelTransform : fromTile.inversePixelTransform;
    FxMatrix44 *mToInv = useForward ? toTile.inversePixelTransform : toTile.pixelTransform;
    if (!mFrom || !mToInv) {
        if (okOut) *okOut = NO;
        return fxPt;
    }
    CGPoint docPt = [mFrom transform2DPoint:fxPt];
    CGPoint outPt = [mToInv transform2DPoint:docPt];
    BOOL finite = isfinite(outPt.x) && isfinite(outPt.y);
    if (okOut) *okOut = finite;
    return finite ? outPt : fxPt;
}

static PBTextureMapping PBComputeTextureMapping(FxImageTile *srcTile,
                                                FxImageTile *dstTile,
                                                NSUInteger srcW,
                                                NSUInteger srcH,
                                                NSUInteger dstW,
                                                NSUInteger dstH,
                                                BOOL *usedMatOut) {
    FxRect srcB = PBValidFxRect(srcTile.tilePixelBounds, srcW, srcH);
    FxRect dstB = PBValidFxRect(dstTile.tilePixelBounds, dstW, dstH);

    // In kFxImageOrigin_TOP_LEFT (FCP 13.0.1), IOSurface row 0 maps to tilePixelBounds.bottom
    // (min Y) and row H maps to tilePixelBounds.top (max Y). In BOTTOM_LEFT, row 0 maps to top.
    BOOL srcTopLeft = (srcTile.imageOrigin == kFxImageOrigin_TOP_LEFT);
    BOOL dstTopLeft = (dstTile.imageOrigin == kFxImageOrigin_TOP_LEFT);

    PBTextureMapping boundsMapping;
    double originU = (double)(dstB.left - srcB.left) / (double)srcW;
    double originV = 0.0;
    double stepVY = 1.0 / (double)srcH;
    if (srcTopLeft == dstTopLeft) {
        originV = dstTopLeft
            ? ((double)(dstB.bottom - srcB.bottom) / (double)srcH)
            : ((double)(srcB.top - dstB.top) / (double)srcH);
        stepVY = 1.0 / (double)srcH;
    } else if (dstTopLeft && !srcTopLeft) {
        originV = (double)(srcB.top - dstB.bottom) / (double)srcH;
        stepVY = -1.0 / (double)srcH;
    } else {
        originV = (double)(dstB.top - srcB.bottom) / (double)srcH;
        stepVY = -1.0 / (double)srcH;
    }
    boundsMapping.dstOriginUV = simd_make_float2((float)originU, (float)originV);
    boundsMapping.dstStepU = simd_make_float2((float)(1.0 / (double)srcW), 0.0f);
    boundsMapping.dstStepV = simd_make_float2(0.0f, (float)stepVY);

    if (PBMatricesNearlyEqual(srcTile.pixelTransform, dstTile.pixelTransform) ||
        !srcTile.pixelTransform || !srcTile.inversePixelTransform ||
        !dstTile.pixelTransform || !dstTile.inversePixelTransform) {
        if (usedMatOut) *usedMatOut = NO;
        return boundsMapping;
    }

    // Map 3 destination Metal corners (0,0), (dstW,0), (0,dstH) -> dstFx -> srcFx -> srcUV
    BOOL useForward = PBShouldUseForwardPixelTransform(dstTile, srcTile);
    double dstY0 = dstTopLeft ? (double)dstB.bottom : (double)dstB.top;
    double dstYStep = dstTopLeft ? (double)dstH : -(double)dstH;
    CGPoint dstFx0 = CGPointMake((CGFloat)dstB.left, (CGFloat)dstY0);
    CGPoint dstFxX = CGPointMake((CGFloat)((double)dstB.left + (double)dstW), (CGFloat)dstY0);
    CGPoint dstFxY = CGPointMake((CGFloat)dstB.left, (CGFloat)(dstY0 + dstYStep));

    BOOL ok0 = NO, okX = NO, okY = NO;
    CGPoint srcFx0 = PBMapPointBetweenTiles(dstFx0, dstTile, srcTile, useForward, &ok0);
    CGPoint srcFxX = PBMapPointBetweenTiles(dstFxX, dstTile, srcTile, useForward, &okX);
    CGPoint srcFxY = PBMapPointBetweenTiles(dstFxY, dstTile, srcTile, useForward, &okY);

    if (ok0 && okX && okY && dstW > 0 && dstH > 0) {
        double u0 = ((double)srcFx0.x - (double)srcB.left) / (double)srcW;
        double v0 = srcTopLeft
            ? (((double)srcFx0.y - (double)srcB.bottom) / (double)srcH)
            : (((double)srcB.top - (double)srcFx0.y) / (double)srcH);
        double uX = ((double)srcFxX.x - (double)srcB.left) / (double)srcW;
        double vX = srcTopLeft
            ? (((double)srcFxX.y - (double)srcB.bottom) / (double)srcH)
            : (((double)srcB.top - (double)srcFxX.y) / (double)srcH);
        double uY = ((double)srcFxY.x - (double)srcB.left) / (double)srcW;
        double vY = srcTopLeft
            ? (((double)srcFxY.y - (double)srcB.bottom) / (double)srcH)
            : (((double)srcB.top - (double)srcFxY.y) / (double)srcH);

        double duX = (uX - u0) / (double)dstW;
        double dvX = (vX - v0) / (double)dstW;
        double duY = (uY - u0) / (double)dstH;
        double dvY = (vY - v0) / (double)dstH;
        double det = duX * dvY - dvX * duY;

        if (isfinite(u0) && isfinite(v0) &&
            isfinite(duX) && isfinite(dvX) &&
            isfinite(duY) && isfinite(dvY) &&
            fabs(det) > 1e-12) {
            PBTextureMapping m;
            m.dstOriginUV = simd_make_float2((float)u0, (float)v0);
            m.dstStepU = simd_make_float2((float)duX, (float)dvX);
            m.dstStepV = simd_make_float2((float)duY, (float)dvY);
            if (usedMatOut) *usedMatOut = YES;
            return m;
        }
    }

    if (usedMatOut) *usedMatOut = NO;
    return boundsMapping;
}

@interface PaoBeautyPlugIn ()
@property (nonatomic, strong) id<PBFaceAnalyzer> faceAnalyzer;
@property (nonatomic, strong) PBMetalRenderer *metalRenderer;
@property (nonatomic, assign) BOOL loggedFirstRender;
@property (nonatomic, copy, nullable) NSString *lastGeometryKey;
@property (nonatomic, assign) uint32_t stateRevision;
@property (nonatomic, assign) BOOL hasLastSrcTile;
@property (nonatomic, assign) FxRect lastSrcTileBounds;
@property (nonatomic, assign) NSUInteger lastSrcTexWidth;
@property (nonatomic, assign) NSUInteger lastSrcTexHeight;
@property (nonatomic, assign) FxImageOrigin lastSrcOrigin;
@end

@implementation PaoBeautyPlugIn

- (nullable instancetype)initWithAPIManager:(id<PROAPIAccessing>)newApiManager {
    if ((self = [super init])) {
        _apiManager = newApiManager;
        _faceAnalyzer = [[PBVisionFaceAnalyzer alloc] init];
        _metalRenderer = [[PBMetalRenderer alloc] init];
        _loggedFirstRender = NO;
        _stateRevision = 0u;
    }
    return self;
}

- (BOOL)properties:(NSDictionary * _Nullable * _Nonnull)properties
             error:(NSError * _Nullable * _Nullable)error {
    if (!properties) {
        return PBFail(error, kFxError_InvalidParameter, @"Host passed nil properties output pointer.");
    }
    *properties = @{
        kFxPropertyKey_MayRemapTime:               @NO,
        kFxPropertyKey_PixelTransformSupport:      @(kFxPixelTransform_ScaleTranslate),
        kFxPropertyKey_NeedsFullBuffer:            @YES,
        kFxPropertyKey_VariesWhenParamsAreStatic:  @NO,
        kFxPropertyKey_ChangesOutputSize:          @NO,
        kFxPropertyKey_DesiredProcessingColorInfo: @(kFxImageColorInfo_RGB_GAMMA_VIDEO)
    };
    return YES;
}

- (BOOL)addParametersWithError:(NSError * _Nullable * _Nullable)error {
    id<FxParameterCreationAPI_v5> api = [_apiManager apiForProtocol:@protocol(FxParameterCreationAPI_v5)];
    if (!api) {
        return PBFail(error, kFxError_APIUnavailable, @"Unable to retrieve FxParameterCreationAPI_v5.");
    }

    BOOL ok = YES;

    // 1. 皮肤与气色
    ok = [api startParameterSubGroup:@"皮肤与气色"
                         parameterID:PBGroupSkinAndTone
                      parameterFlags:kFxParameterFlag_DEFAULT] && ok;
    ok = [api addFloatSliderWithName:@"磨皮"
                         parameterID:PBParamSkinSmooth
                        defaultValue:0.0
                        parameterMin:0.0
                        parameterMax:100.0
                           sliderMin:0.0
                           sliderMax:100.0
                               delta:1.0
                      parameterFlags:kFxParameterFlag_DEFAULT] && ok;
    ok = [api addFloatSliderWithName:@"祛黑眼圈"
                         parameterID:PBParamDarkCircle
                        defaultValue:0.0
                        parameterMin:0.0
                        parameterMax:100.0
                           sliderMin:0.0
                           sliderMax:100.0
                               delta:1.0
                      parameterFlags:kFxParameterFlag_DEFAULT] && ok;
    ok = [api addFloatSliderWithName:@"美白"
                         parameterID:PBParamWhitening
                        defaultValue:0.0
                        parameterMin:0.0
                        parameterMax:100.0
                           sliderMin:0.0
                           sliderMax:100.0
                               delta:1.0
                      parameterFlags:kFxParameterFlag_DEFAULT] && ok;
    ok = [api addFloatSliderWithName:@"白牙"
                         parameterID:PBParamTeethWhiten
                        defaultValue:0.0
                        parameterMin:0.0
                        parameterMax:100.0
                           sliderMin:0.0
                           sliderMax:100.0
                               delta:1.0
                      parameterFlags:kFxParameterFlag_DEFAULT] && ok;
    ok = [api endParameterSubGroup] && ok;

    // 2. 脸型与五官（对齐剪映脸型顺序与正负范围）
    ok = [api startParameterSubGroup:@"脸型与五官"
                         parameterID:PBGroupFaceShape
                      parameterFlags:kFxParameterFlag_DEFAULT] && ok;
    ok = [api addFloatSliderWithName:@"流畅脸"
                         parameterID:PBParamSmoothContour
                        defaultValue:0.0 parameterMin:0.0 parameterMax:100.0
                           sliderMin:0.0 sliderMax:100.0 delta:1.0
                      parameterFlags:kFxParameterFlag_DEFAULT] && ok;
    ok = [api addFloatSliderWithName:@"小脸"
                         parameterID:PBParamSmallFace
                        defaultValue:0.0 parameterMin:0.0 parameterMax:100.0
                           sliderMin:0.0 sliderMax:100.0 delta:1.0
                      parameterFlags:kFxParameterFlag_DEFAULT] && ok;
    ok = [api addFloatSliderWithName:@"瘦脸"
                         parameterID:PBParamSlimFace
                        defaultValue:0.0 parameterMin:0.0 parameterMax:100.0
                           sliderMin:0.0 sliderMax:100.0 delta:1.0
                      parameterFlags:kFxParameterFlag_DEFAULT] && ok;
    ok = [api addFloatSliderWithName:@"窄脸"
                         parameterID:PBParamNarrowFace
                        defaultValue:0.0 parameterMin:-50.0 parameterMax:50.0
                           sliderMin:-50.0 sliderMax:50.0 delta:1.0
                      parameterFlags:kFxParameterFlag_DEFAULT] && ok;
    ok = [api addFloatSliderWithName:@"下颌线"
                         parameterID:PBParamJawline
                        defaultValue:0.0 parameterMin:0.0 parameterMax:100.0
                           sliderMin:0.0 sliderMax:100.0 delta:1.0
                      parameterFlags:kFxParameterFlag_DEFAULT] && ok;
    ok = [api addFloatSliderWithName:@"下颌骨"
                         parameterID:PBParamJawbone
                        defaultValue:0.0 parameterMin:0.0 parameterMax:100.0
                           sliderMin:0.0 sliderMax:100.0 delta:1.0
                      parameterFlags:kFxParameterFlag_DEFAULT] && ok;
    ok = [api addFloatSliderWithName:@"颧骨"
                         parameterID:PBParamCheekbone
                        defaultValue:0.0 parameterMin:0.0 parameterMax:100.0
                           sliderMin:0.0 sliderMax:100.0 delta:1.0
                      parameterFlags:kFxParameterFlag_DEFAULT] && ok;
    ok = [api addFloatSliderWithName:@"短脸"
                         parameterID:PBParamShortFace
                        defaultValue:0.0 parameterMin:0.0 parameterMax:100.0
                           sliderMin:0.0 sliderMax:100.0 delta:1.0
                      parameterFlags:kFxParameterFlag_DEFAULT] && ok;
    ok = [api addFloatSliderWithName:@"V脸"
                         parameterID:PBParamVFace
                        defaultValue:0.0 parameterMin:0.0 parameterMax:100.0
                           sliderMin:0.0 sliderMax:100.0 delta:1.0
                      parameterFlags:kFxParameterFlag_DEFAULT] && ok;
    ok = [api addFloatSliderWithName:@"下巴长短"
                         parameterID:PBParamChinLength
                        defaultValue:0.0 parameterMin:-50.0 parameterMax:50.0
                           sliderMin:-50.0 sliderMax:50.0 delta:1.0
                      parameterFlags:kFxParameterFlag_DEFAULT] && ok;
    ok = [api addFloatSliderWithName:@"下庭"
                         parameterID:PBParamLowerCourt
                        defaultValue:0.0 parameterMin:-50.0 parameterMax:50.0
                           sliderMin:-50.0 sliderMax:50.0 delta:1.0
                      parameterFlags:kFxParameterFlag_DEFAULT] && ok;
    ok = [api addFloatSliderWithName:@"中庭"
                         parameterID:PBParamMidCourt
                        defaultValue:0.0 parameterMin:-50.0 parameterMax:50.0
                           sliderMin:-50.0 sliderMax:50.0 delta:1.0
                      parameterFlags:kFxParameterFlag_DEFAULT] && ok;
    ok = [api addFloatSliderWithName:@"上庭"
                         parameterID:PBParamUpperCourt
                        defaultValue:0.0 parameterMin:-50.0 parameterMax:50.0
                           sliderMin:-50.0 sliderMax:50.0 delta:1.0
                      parameterFlags:kFxParameterFlag_DEFAULT] && ok;
    ok = [api addFloatSliderWithName:@"发际线"
                         parameterID:PBParamHairline
                        defaultValue:0.0 parameterMin:-50.0 parameterMax:50.0
                           sliderMin:-50.0 sliderMax:50.0 delta:1.0
                      parameterFlags:kFxParameterFlag_DEFAULT] && ok;
    ok = [api addFloatSliderWithName:@"大眼"
                         parameterID:PBParamBigEye
                        defaultValue:0.0 parameterMin:0.0 parameterMax:100.0
                           sliderMin:0.0 sliderMax:100.0 delta:1.0
                      parameterFlags:kFxParameterFlag_DEFAULT] && ok;
    ok = [api addFloatSliderWithName:@"遮罩扩展"
                         parameterID:PBParamMaskExpand
                        defaultValue:0.0 parameterMin:-100.0 parameterMax:100.0
                           sliderMin:-100.0 sliderMax:100.0 delta:1.0
                      parameterFlags:kFxParameterFlag_DEFAULT] && ok;
    ok = [api addFloatSliderWithName:@"遮罩羽化"
                         parameterID:PBParamMaskFeather
                        defaultValue:55.0
                        parameterMin:0.0
                        parameterMax:100.0
                           sliderMin:0.0
                           sliderMax:100.0
                               delta:1.0
                      parameterFlags:kFxParameterFlag_DEFAULT] && ok;
    ok = [api endParameterSubGroup] && ok;

    // 3. 稳定与调试
    ok = [api startParameterSubGroup:@"稳定与调试"
                         parameterID:PBGroupStability
                      parameterFlags:kFxParameterFlag_DEFAULT] && ok;
    ok = [api addToggleButtonWithName:@"时域防抖平滑"
                          parameterID:PBParamTemporalStabilize
                         defaultValue:YES
                       parameterFlags:kFxParameterFlag_DEFAULT] && ok;
    ok = [api addPopupMenuWithName:@"调试视图"
                       parameterID:PBParamDebugView
                      defaultValue:0
                       menuEntries:@[
                           @"正常画面",
                           @"特征点与流畅脸轮廓线",
                           @"皮肤+黑眼圈+白牙遮罩热力图",
                           @"形变遮罩视图"
                       ]
                    parameterFlags:kFxParameterFlag_DEFAULT] && ok;
    NSString *currentVer = PBCurrentBundleVersionString([NSBundle bundleForClass:[self class]]);
    NSString *initialStatus = [NSString stringWithFormat:@"v%@（点击下方检查更新）", currentVer];
    ok = [api addStringParameterWithName:@"插件版本"
                             parameterID:PBParamUpdateStatus
                            defaultValue:initialStatus
                          parameterFlags:(kFxParameterFlag_NOT_ANIMATABLE | kFxParameterFlag_DISABLED)] && ok;
    ok = [api addPushButtonWithName:@"检查 / 一键更新"
                        parameterID:PBParamCheckUpdate
                           selector:@selector(checkForUpdatesAndLaunch)
                     parameterFlags:kFxParameterFlag_NOT_ANIMATABLE] && ok;
    ok = [api endParameterSubGroup] && ok;

    if (!ok) {
        return PBFail(error, kFxError_InvalidParameter, @"Failed to register one or more PaoBeauty parameters.");
    }
    [self refreshUpdateStatusInBackgroundIfNeeded];
    return YES;
}

static NSString *gPBUpdateStatusCache = nil;
static CFAbsoluteTime gPBUpdateLastCheckTime = 0.0;
static BOOL gPBUpdateCheckInFlight = NO;

- (void)applyUpdateStatusText:(NSString *)statusText {
    if (statusText.length == 0) return;
    __weak PaoBeautyPlugIn *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        PaoBeautyPlugIn *strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.apiManager) return;
        id<FxCustomParameterActionAPI_v4> actionAPI =
            [strongSelf.apiManager apiForProtocol:@protocol(FxCustomParameterActionAPI_v4)];
        BOOL started = NO;
        @try {
            if (actionAPI) {
                [actionAPI startAction:strongSelf];
                started = YES;
            }
            id<FxParameterSettingAPI_v5> setAPI =
                [strongSelf.apiManager apiForProtocol:@protocol(FxParameterSettingAPI_v5)];
            if (setAPI) {
                [setAPI setStringParameterValue:statusText toParameter:PBParamUpdateStatus];
            }
        } @catch (NSException *exception) {
            os_log_error(PBPluginLog(), "Update status write skipped: %{public}@", exception.reason);
        } @finally {
            if (started && actionAPI) {
                @try {
                    [actionAPI endAction:strongSelf];
                } @catch (NSException *exception) {
                    (void)exception;
                }
            }
        }
    });
}

- (void)refreshUpdateStatusInBackgroundIfNeeded {
    // Only run background check in real FxPlug host (never in offline unit tests without setting API)
    if (![_apiManager apiForProtocol:@protocol(FxParameterSettingAPI_v5)] &&
        ![_apiManager apiForProtocol:@protocol(FxCustomParameterActionAPI_v4)]) {
        return;
    }

    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    NSString *cached = nil;
    BOOL shouldFetch = NO;
    @synchronized ([PaoBeautyPlugIn class]) {
        if (gPBUpdateStatusCache.length > 0 && (now - gPBUpdateLastCheckTime) < 1800.0) {
            cached = gPBUpdateStatusCache;
        } else if (!gPBUpdateCheckInFlight) {
            gPBUpdateCheckInFlight = YES;
            shouldFetch = YES;
        }
    }

    if (cached) {
        [self applyUpdateStatusText:cached];
        return;
    }
    if (!shouldFetch) {
        return;
    }

    NSString *currentVer = PBCurrentBundleVersionString([NSBundle bundleForClass:[self class]]);
    __weak PaoBeautyPlugIn *weakSelf = self;
    PBCheckLatestGitHubRelease(currentVer, ^(PBReleaseInfo * _Nullable info, BOOL hasUpdate, NSError * _Nullable error) {
        NSString *status = nil;
        if (info && !error) {
            status = hasUpdate
                ? [NSString stringWithFormat:@"发现新版本 v%@ · 点击下方一键更新", info.versionString]
                : [NSString stringWithFormat:@"v%@ · 已是最新", currentVer];
        }
        @synchronized ([PaoBeautyPlugIn class]) {
            gPBUpdateCheckInFlight = NO;
            if (status.length > 0) {
                gPBUpdateStatusCache = status;
                gPBUpdateLastCheckTime = CFAbsoluteTimeGetCurrent();
            }
        }
        if (status.length > 0) {
            [weakSelf applyUpdateStatusText:status];
        }
    });
}

- (void)checkForUpdatesAndLaunch {
    NSString *cached = nil;
    @synchronized ([PaoBeautyPlugIn class]) {
        cached = gPBUpdateStatusCache;
    }
    if (cached.length > 0) {
        id<FxParameterSettingAPI_v5> setAPI =
            [_apiManager apiForProtocol:@protocol(FxParameterSettingAPI_v5)];
        if (setAPI) {
            @try {
                [setAPI setStringParameterValue:cached toParameter:PBParamUpdateStatus];
            } @catch (NSException *exception) {
                (void)exception;
            }
        }
    }

    // Resolve enclosing PaoBeauty.app (pluginkit -> PlugIns -> Contents -> PaoBeauty.app)
    NSURL *pluginURL = [NSBundle bundleForClass:[self class]].bundleURL;
    NSURL *appURL = pluginURL.URLByDeletingLastPathComponent.URLByDeletingLastPathComponent.URLByDeletingLastPathComponent;
    if (![appURL.pathExtension isEqualToString:@"app"] ||
        ![[NSFileManager defaultManager] fileExistsAtPath:appURL.path]) {
        appURL = [NSURL fileURLWithPath:@"/Applications/PaoBeauty.app"];
    }

    NSWorkspaceOpenConfiguration *config = [NSWorkspaceOpenConfiguration configuration];
    config.activates = YES;
    config.arguments = @[@"--check-update"];
    [[NSWorkspace sharedWorkspace] openApplicationAtURL:appURL
                                          configuration:config
                                      completionHandler:^(NSRunningApplication * _Nullable app, NSError * _Nullable error) {
        (void)app;
        if (error) {
            os_log_error(PBPluginLog(), "Failed to launch updater app: %{public}@", error.localizedDescription);
            [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:PBGitHubReleasesPageURL]];
        }
    }];
}

- (BOOL)parameterChanged:(UInt32)paramID
                  atTime:(CMTime)time
                   error:(NSError * _Nullable * _Nullable)error {
    (void)paramID;
    (void)time;
    (void)error;
    @synchronized (self) {
        _stateRevision++;
    }
    @synchronized (_faceAnalyzer) {
        [_faceAnalyzer resetTemporalState];
        _hasLastSrcTile = NO;
    }
    return YES;
}

- (BOOL)pluginState:(NSData * _Nullable * _Nonnull)pluginState
             atTime:(CMTime)renderTime
            quality:(FxQuality)qualityLevel
              error:(NSError * _Nullable * _Nullable)error {
    (void)qualityLevel;
    if (!pluginState) {
        return PBFail(error, kFxError_InvalidParameter, @"Host passed nil pluginState output pointer.");
    }

    id<FxParameterRetrievalAPI_v6> api = [_apiManager apiForProtocol:@protocol(FxParameterRetrievalAPI_v6)];
    if (!api) {
        return PBFail(error, kFxError_APIUnavailable, @"Unable to retrieve FxParameterRetrievalAPI_v6.");
    }

    PBBeautyParams params = PBBeautyParamsDefault();
    double v = 0.0;

    if ([api getFloatValue:&v fromParameter:PBParamSkinSmooth atTime:renderTime]) {
        params.skinSmooth = PBClampFloat(v, 0.0f, 100.0f);
    }
    if ([api getFloatValue:&v fromParameter:PBParamDarkCircle atTime:renderTime]) {
        params.darkCircle = PBClampFloat(v, 0.0f, 100.0f);
    }
    if ([api getFloatValue:&v fromParameter:PBParamWhitening atTime:renderTime]) {
        params.whitening = PBClampFloat(v, 0.0f, 100.0f);
    }
    if ([api getFloatValue:&v fromParameter:PBParamTeethWhiten atTime:renderTime]) {
        params.teethWhiten = PBClampFloat(v, 0.0f, 100.0f);
    }
    if ([api getFloatValue:&v fromParameter:PBParamSmoothContour atTime:renderTime]) {
        params.smoothContour = PBClampFloat(v, 0.0f, 100.0f);
    }
    if ([api getFloatValue:&v fromParameter:PBParamSmallFace atTime:renderTime]) {
        params.smallFace = PBClampFloat(v, 0.0f, 100.0f);
    }
    if ([api getFloatValue:&v fromParameter:PBParamSlimFace atTime:renderTime]) {
        params.slimFace = PBClampFloat(v, 0.0f, 100.0f);
    }
    if ([api getFloatValue:&v fromParameter:PBParamNarrowFace atTime:renderTime]) {
        params.narrowFace = PBClampFloat(v, -50.0f, 50.0f);
    }
    if ([api getFloatValue:&v fromParameter:PBParamJawline atTime:renderTime]) {
        params.jawline = PBClampFloat(v, 0.0f, 100.0f);
    }
    if ([api getFloatValue:&v fromParameter:PBParamJawbone atTime:renderTime]) {
        params.jawbone = PBClampFloat(v, 0.0f, 100.0f);
    }
    if ([api getFloatValue:&v fromParameter:PBParamCheekbone atTime:renderTime]) {
        params.cheekbone = PBClampFloat(v, 0.0f, 100.0f);
    }
    if ([api getFloatValue:&v fromParameter:PBParamShortFace atTime:renderTime]) {
        params.shortFace = PBClampFloat(v, 0.0f, 100.0f);
    }
    if ([api getFloatValue:&v fromParameter:PBParamVFace atTime:renderTime]) {
        params.vFace = PBClampFloat(v, 0.0f, 100.0f);
    }
    if ([api getFloatValue:&v fromParameter:PBParamChinLength atTime:renderTime]) {
        params.chinLength = PBClampFloat(v, -50.0f, 50.0f);
    }
    if ([api getFloatValue:&v fromParameter:PBParamLowerCourt atTime:renderTime]) {
        params.lowerCourt = PBClampFloat(v, -50.0f, 50.0f);
    }
    if ([api getFloatValue:&v fromParameter:PBParamMidCourt atTime:renderTime]) {
        params.midCourt = PBClampFloat(v, -50.0f, 50.0f);
    }
    if ([api getFloatValue:&v fromParameter:PBParamUpperCourt atTime:renderTime]) {
        params.upperCourt = PBClampFloat(v, -50.0f, 50.0f);
    }
    if ([api getFloatValue:&v fromParameter:PBParamHairline atTime:renderTime]) {
        params.hairline = PBClampFloat(v, -50.0f, 50.0f);
    }
    if ([api getFloatValue:&v fromParameter:PBParamBigEye atTime:renderTime]) {
        params.bigEye = PBClampFloat(v, 0.0f, 100.0f);
    }
    if ([api getFloatValue:&v fromParameter:PBParamMaskExpand atTime:renderTime]) {
        params.maskExpand = PBClampFloat(v, -100.0f, 100.0f);
    }
    if ([api getFloatValue:&v fromParameter:PBParamMaskFeather atTime:renderTime]) {
        params.maskFeather = PBClampFloat(v, 0.0f, 100.0f);
    }

    BOOL stabilize = YES;
    if ([api getBoolValue:&stabilize fromParameter:PBParamTemporalStabilize atTime:renderTime]) {
        params.temporalStabilize = stabilize ? 1u : 0u;
    }

    int debugMode = 0;
    if ([api getIntValue:&debugMode fromParameter:PBParamDebugView atTime:renderTime]) {
        if (debugMode >= (int)PBDebugViewNormal && debugMode <= (int)PBDebugViewWarpMask) {
            params.debugView = (uint32_t)debugMode;
        }
    }

    @synchronized (self) {
        params.stateRevision = _stateRevision;
    }

    *pluginState = [NSData dataWithBytes:&params length:sizeof(params)];
    return YES;
}

- (BOOL)destinationImageRect:(FxRect *)destinationImageRect
                sourceImages:(NSArray<FxImageTile *> *)sourceImages
            destinationImage:(FxImageTile *)destinationImage
                 pluginState:(nullable NSData *)pluginState
                      atTime:(CMTime)renderTime
                       error:(NSError * _Nullable * _Nullable)outError {
    (void)pluginState;
    (void)renderTime;
    if (!destinationImageRect || sourceImages.count == 0) {
        return PBFail(outError, kFxError_InvalidParameter, @"Missing source image for destinationImageRect.");
    }
    FxImageTile *srcTile = sourceImages.firstObject;
    FxRect srcBounds = srcTile.imagePixelBounds;
    if (destinationImage &&
        !PBMatricesNearlyEqual(srcTile.pixelTransform, destinationImage.pixelTransform) &&
        srcTile.pixelTransform && srcTile.inversePixelTransform &&
        destinationImage.pixelTransform && destinationImage.inversePixelTransform) {
        BOOL useForward = PBShouldUseForwardPixelTransform(srcTile, destinationImage);
        CGPoint corners[4] = {
            CGPointMake((CGFloat)srcBounds.left,  (CGFloat)srcBounds.bottom),
            CGPointMake((CGFloat)srcBounds.right, (CGFloat)srcBounds.bottom),
            CGPointMake((CGFloat)srcBounds.right, (CGFloat)srcBounds.top),
            CGPointMake((CGFloat)srcBounds.left,  (CGFloat)srcBounds.top)
        };
        double minX = HUGE_VAL, minY = HUGE_VAL;
        double maxX = -HUGE_VAL, maxY = -HUGE_VAL;
        BOOL allOK = YES;
        for (int i = 0; i < 4; i++) {
            BOOL ok = NO;
            CGPoint mapped = PBMapPointBetweenTiles(corners[i], srcTile, destinationImage, useForward, &ok);
            if (!ok) {
                allOK = NO;
                break;
            }
            minX = fmin(minX, (double)mapped.x);
            minY = fmin(minY, (double)mapped.y);
            maxX = fmax(maxX, (double)mapped.x);
            maxY = fmax(maxY, (double)mapped.y);
        }
        if (allOK && maxX > minX && maxY > minY) {
            FxRect dstBounds = {
                (int32_t)floor(minX),
                (int32_t)floor(minY),
                (int32_t)ceil(maxX),
                (int32_t)ceil(maxY)
            };
            *destinationImageRect = dstBounds;
            return YES;
        }
    }
    *destinationImageRect = srcBounds;
    return YES;
}

- (BOOL)sourceTileRect:(FxRect *)sourceTileRect
      sourceImageIndex:(NSUInteger)sourceImageIndex
          sourceImages:(NSArray<FxImageTile *> *)sourceImages
   destinationTileRect:(FxRect)destinationTileRect
      destinationImage:(FxImageTile *)destinationImage
           pluginState:(nullable NSData *)pluginState
                atTime:(CMTime)renderTime
                 error:(NSError * _Nullable * _Nullable)outError {
    (void)destinationTileRect;
    (void)destinationImage;
    (void)pluginState;
    (void)renderTime;
    if (!sourceTileRect || sourceImageIndex >= sourceImages.count) {
        return PBFail(outError, kFxError_InvalidParameter, @"Invalid source image index for sourceTileRect.");
    }
    *sourceTileRect = sourceImages[sourceImageIndex].imagePixelBounds;
    return YES;
}

- (BOOL)renderDestinationImage:(FxImageTile *)destinationImage
                  sourceImages:(NSArray<FxImageTile *> *)sourceImages
                   pluginState:(nullable NSData *)pluginState
                        atTime:(CMTime)renderTime
                         error:(NSError * _Nullable * _Nullable)outError {
    if (sourceImages.count == 0 || !destinationImage) {
        return PBFail(outError, kFxError_InvalidParameter, @"Missing source or destination FxImageTile.");
    }

    FxImageTile *srcTile = sourceImages.firstObject;
    if (!srcTile.ioSurface || !destinationImage.ioSurface) {
        return PBFail(outError, kFxError_InvalidParameter, @"FxImageTile IOSurface is nil.");
    }

    PBBeautyParams params = PBBeautyParamsDefault();
    if (pluginState && pluginState.length == sizeof(PBBeautyParams)) {
        PBBeautyParams decoded;
        [pluginState getBytes:&decoded length:sizeof(decoded)];
        if (decoded.version == PB_PARAMS_VERSION) {
            params = decoded;
        }
    }

    id<MTLDevice> srcDevice = [_metalRenderer deviceForRegistryID:srcTile.deviceRegistryID];
    id<MTLDevice> dstDevice = [_metalRenderer deviceForRegistryID:destinationImage.deviceRegistryID];
    if (!srcDevice || !dstDevice) {
        return PBFail(outError, kFxError_InvalidParameter, @"No Metal device available for rendering.");
    }

    id<MTLTexture> inTex = [srcTile metalTextureForDevice:srcDevice];
    id<MTLTexture> outTex = [destinationImage metalTextureForDevice:dstDevice];
    if (!inTex || !outTex) {
        return PBFail(outError, kFxError_InvalidParameter, @"Failed to obtain zero-copy MTLTexture from FxImageTile.");
    }

    // Fast path: skip Vision & multi-pass beauty when all sliders are 0 and debug view is Normal
    PBFaceData faceData;
    memset(&faceData, 0, sizeof(faceData));
    NSData *matteBytes = nil;
    NSUInteger matteW = 0;
    NSUInteger matteH = 0;
    if (PBBeautyParamsNeedsProcessing(params)) {
        IOSurfaceRef surface = (__bridge IOSurfaceRef)srcTile.ioSurface;
        NSError *visionError = nil;
        BOOL needPersonMatte = (PBBeautyParamsNeedsWarp(params) != 0);
        @synchronized (_faceAnalyzer) {
            FxRect curTile = srcTile.tilePixelBounds;
            NSUInteger curW = inTex.width;
            NSUInteger curH = inTex.height;
            FxImageOrigin curOrigin = srcTile.imageOrigin;
            if (_hasLastSrcTile &&
                (curTile.left != _lastSrcTileBounds.left ||
                 curTile.bottom != _lastSrcTileBounds.bottom ||
                 curTile.right != _lastSrcTileBounds.right ||
                 curTile.top != _lastSrcTileBounds.top ||
                 curW != _lastSrcTexWidth ||
                 curH != _lastSrcTexHeight ||
                 curOrigin != _lastSrcOrigin)) {
                [_faceAnalyzer resetTemporalState];
            }
            _hasLastSrcTile = YES;
            _lastSrcTileBounds = curTile;
            _lastSrcTexWidth = curW;
            _lastSrcTexHeight = curH;
            _lastSrcOrigin = curOrigin;

            if ([_faceAnalyzer respondsToSelector:@selector(analyzeIOSurface:atTime:enableStabilization:generatePersonMatte:error:)]) {
                faceData = [_faceAnalyzer analyzeIOSurface:surface
                                                    atTime:renderTime
                                       enableStabilization:(params.temporalStabilize != 0)
                                       generatePersonMatte:needPersonMatte
                                                     error:&visionError];
                if (needPersonMatte && faceData.hasFace &&
                    [_faceAnalyzer respondsToSelector:@selector(latestPersonMatteBytes)]) {
                    matteBytes = _faceAnalyzer.latestPersonMatteBytes;
                    matteW = _faceAnalyzer.latestPersonMatteWidth;
                    matteH = _faceAnalyzer.latestPersonMatteHeight;
                }
            } else {
                faceData = [_faceAnalyzer analyzeIOSurface:surface
                                                    atTime:renderTime
                                       enableStabilization:(params.temporalStabilize != 0)
                                                     error:&visionError];
            }
        }
        if (visionError) {
            os_log_error(PBPluginLog(), "Vision analysis warning: %{public}@", visionError.localizedDescription);
        }
    } else {
        @synchronized (_faceAnalyzer) {
            [_faceAnalyzer resetTemporalState];
            _hasLastSrcTile = NO;
        }
    }

    BOOL usedMat = NO;
    PBTextureMapping mapping = PBComputeTextureMapping(srcTile, destinationImage,
                                                       inTex.width, inTex.height,
                                                       outTex.width, outTex.height,
                                                       &usedMat);

    @synchronized (self) {
        FxRect sTile = srcTile.tilePixelBounds;
        FxRect sImg = srcTile.imagePixelBounds;
        FxRect dTile = destinationImage.tilePixelBounds;
        FxRect dImg = destinationImage.imagePixelBounds;
        NSString *geoKey = [NSString stringWithFormat:@"%lux%lu:%d,%d,%d,%d:%.3f:%lux%lu:%d,%d,%d,%d:%.3f:%d",
                            (unsigned long)inTex.width, (unsigned long)inTex.height,
                            sTile.left, sTile.bottom, sTile.right, sTile.top, srcTile.scaleX,
                            (unsigned long)outTex.width, (unsigned long)outTex.height,
                            dTile.left, dTile.bottom, dTile.right, dTile.top, destinationImage.scaleX,
                            usedMat ? 1 : 0];
        if (!_loggedFirstRender || ![_lastGeometryKey isEqualToString:geoKey]) {
            _loggedFirstRender = YES;
            _lastGeometryKey = geoKey;
            IOSurfaceRef srcSurf = (__bridge IOSurfaceRef)srcTile.ioSurface;
            IOSurfaceRef dstSurf = (__bridge IOSurfaceRef)destinationImage.ioSurface;
            os_log(PBPluginLog(),
                   "PaoBeauty geom: srcTex=%lux%lu surf=%zux%zu fmt=0x%x orig=%lu tile=(%d,%d,%d,%d) img=(%d,%d,%d,%d) scale=(%.3f,%.3f); dstTex=%lux%lu surf=%zux%zu fmt=0x%x orig=%lu tile=(%d,%d,%d,%d) img=(%d,%d,%d,%d) scale=(%.3f,%.3f); usedMat=%d originUV=(%.4f,%.4f) stepU=(%.6f,%.6f) stepV=(%.6f,%.6f); debug=%u smooth=%.1f dc=%.1f hasFace=%u pts=%u fw=%.2f",
                   (unsigned long)inTex.width, (unsigned long)inTex.height,
                   IOSurfaceGetWidth(srcSurf), IOSurfaceGetHeight(srcSurf),
                   (unsigned int)IOSurfaceGetPixelFormat(srcSurf),
                   (unsigned long)srcTile.imageOrigin,
                   sTile.left, sTile.bottom, sTile.right, sTile.top,
                   sImg.left, sImg.bottom, sImg.right, sImg.top,
                   srcTile.scaleX, srcTile.scaleY,
                   (unsigned long)outTex.width, (unsigned long)outTex.height,
                   IOSurfaceGetWidth(dstSurf), IOSurfaceGetHeight(dstSurf),
                   (unsigned int)IOSurfaceGetPixelFormat(dstSurf),
                   (unsigned long)destinationImage.imageOrigin,
                   dTile.left, dTile.bottom, dTile.right, dTile.top,
                   dImg.left, dImg.bottom, dImg.right, dImg.top,
                   destinationImage.scaleX, destinationImage.scaleY,
                   usedMat ? 1 : 0,
                   mapping.dstOriginUV.x, mapping.dstOriginUV.y,
                   mapping.dstStepU.x, mapping.dstStepU.y,
                   mapping.dstStepV.x, mapping.dstStepV.y,
                   params.debugView, params.skinSmooth, params.darkCircle,
                   faceData.hasFace, faceData.allPointCount, faceData.faceWeight);
        }
    }

    return [_metalRenderer renderFromTexture:inTex
                                   toTexture:outTex
                            deviceRegistryID:destinationImage.deviceRegistryID
                                      params:params
                                        face:&faceData
                            personMatteBytes:matteBytes.bytes
                                  matteWidth:matteW
                                 matteHeight:matteH
                                     mapping:mapping
                                       error:outError];
}

@end
