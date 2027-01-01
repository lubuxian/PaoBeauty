#import "PBVisionFaceAnalyzer.h"
#import "PBOneEuroFilter.h"
#import "PBFaceGeometry.h"
#import <CoreImage/CoreImage.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#import <Vision/Vision.h>
#import <math.h>
#import <string.h>

static const CGFloat kPBVisionMaxDimension = 960.0;
static const CGFloat kPBVisionROIFaceMinPx = 160.0;
static const CGFloat kPBVisionROIPadScale = 3.0;
static const CGFloat kPBVisionROIMinSidePx = 220.0;
static const CGFloat kPBVisionROITargetDim = 512.0;

static inline simd_float2 PBVisionPointToMetalUV(CGPoint pt, CGRect box) {
    float vx = (float)(box.origin.x + pt.x * box.size.width);
    float vy = (float)(box.origin.y + pt.y * box.size.height);
    if (!isfinite(vx)) vx = 0.0f;
    if (!isfinite(vy)) vy = 0.0f;
    return simd_make_float2(vx, 1.0f - vy);
}

static uint32_t PBCopyRegion(VNFaceLandmarkRegion2D * _Nullable region,
                             CGRect box,
                             simd_float2 *dst,
                             uint32_t maxCount) {
    if (!region || !dst || maxCount == 0) {
        return 0;
    }
    const NSUInteger count = region.pointCount;
    const CGPoint *points = region.normalizedPoints;
    if (count == 0 || !points) {
        return 0;
    }
    uint32_t outCount = 0;
    for (NSUInteger i = 0; i < count && outCount < maxCount; i++) {
        if (!isfinite(points[i].x) || !isfinite(points[i].y)) {
            continue;
        }
        dst[outCount++] = PBVisionPointToMetalUV(points[i], box);
    }
    return outCount;
}

static VNFaceObservation * _Nullable PBSelectPrimaryFace(NSArray<VNFaceObservation *> *faces) {
    VNFaceObservation *best = nil;
    double bestScore = -1.0;
    for (VNFaceObservation *face in faces) {
        CGRect b = face.boundingBox;
        double area = (double)b.size.width * (double)b.size.height;
        double conf = (double)MAX(0.05f, face.confidence);
        double score = area * conf;
        if (score > bestScore) {
            bestScore = score;
            best = face;
        }
    }
    return best;
}

static PBFaceData PBExtractFaceDataFromObservation(VNFaceObservation *face, CGRect mappedBox) {
    PBFaceData data;
    memset(&data, 0, sizeof(data));
    if (!face) {
        return data;
    }
    data.hasFace = 1;
    data.confidence = face.confidence;
    data.yawRadians = face.yaw ? face.yaw.floatValue : 0.0f;
    data.rollRadians = face.roll ? face.roll.floatValue : 0.0f;
    data.boundingBoxUV = simd_make_float4((float)CGRectGetMinX(mappedBox),
                                          (float)(1.0 - CGRectGetMaxY(mappedBox)),
                                          (float)CGRectGetMaxX(mappedBox),
                                          (float)(1.0 - CGRectGetMinY(mappedBox)));

    VNFaceLandmarks2D *lm = face.landmarks;
    if (lm) {
        data.allPointCount = PBCopyRegion(lm.allPoints, mappedBox, data.allPoints, PB_MAX_ALL_POINTS);
        data.contourCount = PBCopyRegion(lm.faceContour, mappedBox, data.faceContour, PB_MAX_CONTOUR);
        data.leftEyebrowCount = PBCopyRegion(lm.leftEyebrow, mappedBox, data.leftEyebrow, PB_MAX_EYEBROW);
        data.rightEyebrowCount = PBCopyRegion(lm.rightEyebrow, mappedBox, data.rightEyebrow, PB_MAX_EYEBROW);
        data.leftEyeCount = PBCopyRegion(lm.leftEye, mappedBox, data.leftEye, PB_MAX_EYE);
        data.rightEyeCount = PBCopyRegion(lm.rightEye, mappedBox, data.rightEye, PB_MAX_EYE);
        data.noseCount = PBCopyRegion(lm.nose, mappedBox, data.nose, PB_MAX_NOSE);
        data.noseCrestCount = PBCopyRegion(lm.noseCrest, mappedBox, data.noseCrest, PB_MAX_NOSE_CREST);
        data.outerLipsCount = PBCopyRegion(lm.outerLips, mappedBox, data.outerLips, PB_MAX_OUTER_LIPS);
        data.innerLipsCount = PBCopyRegion(lm.innerLips, mappedBox, data.innerLips, PB_MAX_INNER_LIPS);

        if (lm.leftPupil && lm.leftPupil.pointCount > 0 &&
            lm.rightPupil && lm.rightPupil.pointCount > 0 &&
            lm.leftPupil.normalizedPoints && lm.rightPupil.normalizedPoints) {
            data.leftPupil = PBVisionPointToMetalUV(lm.leftPupil.normalizedPoints[0], mappedBox);
            data.rightPupil = PBVisionPointToMetalUV(lm.rightPupil.normalizedPoints[0], mappedBox);
            data.hasPupils = 1;
        }
    }
    return data;
}

@interface PBVisionFaceAnalyzer ()
@property (nonatomic, strong) CIContext *ciContext;
@property (nonatomic, strong) PBOneEuroFilter *stabilizer;
@property (nonatomic, strong, nullable, readwrite) NSData *latestPersonMatteBytes;
@property (nonatomic, assign, readwrite) NSUInteger latestPersonMatteWidth;
@property (nonatomic, assign, readwrite) NSUInteger latestPersonMatteHeight;
@end

@implementation PBVisionFaceAnalyzer

- (instancetype)init {
    if ((self = [super init])) {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        NSDictionary *opts = @{
            kCIContextCacheIntermediates: @NO,
            kCIContextWorkingColorSpace: NSNull.null,
            kCIContextOutputColorSpace: NSNull.null
        };
        if (device) {
            _ciContext = [CIContext contextWithMTLDevice:device options:opts];
        } else {
            _ciContext = [CIContext contextWithOptions:opts];
        }
        _stabilizer = [[PBOneEuroFilter alloc] initWithMinCutoff:1.2f beta:2.0f dCutoff:1.5f];
    }
    return self;
}

- (void)resetTemporalState {
    [_stabilizer reset];
    _latestPersonMatteBytes = nil;
    _latestPersonMatteWidth = 0;
    _latestPersonMatteHeight = 0;
}

- (CGImageRef)createVisionCGImageFromIOSurface:(IOSurfaceRef)surface {
    if (!surface || !_ciContext) {
        return NULL;
    }
    CIImage *ci = [CIImage imageWithIOSurface:surface
                                      options:@{kCIImageColorSpace: NSNull.null}];
    CGRect extent = ci.extent;
    if (CGRectIsEmpty(extent) || !isfinite(extent.size.width) || !isfinite(extent.size.height)) {
        return NULL;
    }

    CGFloat maxDim = MAX(extent.size.width, extent.size.height);
    if (maxDim > kPBVisionMaxDimension && maxDim > 0.0) {
        CGFloat scale = kPBVisionMaxDimension / maxDim;
        ci = [ci imageByApplyingTransform:CGAffineTransformMakeScale(scale, scale)];
        extent = CGRectIntegral(ci.extent);
    }

    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGImageRef cgImage = [_ciContext createCGImage:ci
                                           fromRect:extent
                                             format:kCIFormatRGBA8
                                         colorSpace:srgb];
    CGColorSpaceRelease(srgb);
    return cgImage;
}

- (PBFaceData)analyzeIOSurface:(IOSurfaceRef)surface
                        atTime:(CMTime)time
           enableStabilization:(BOOL)stabilize
                         error:(NSError * _Nullable * _Nullable)error {
    return [self analyzeIOSurface:surface
                           atTime:time
              enableStabilization:stabilize
              generatePersonMatte:NO
                            error:error];
}

- (PBFaceData)analyzeIOSurface:(IOSurfaceRef)surface
                        atTime:(CMTime)time
           enableStabilization:(BOOL)stabilize
           generatePersonMatte:(BOOL)generatePersonMatte
                         error:(NSError * _Nullable * _Nullable)error {
    PBFaceData data;
    memset(&data, 0, sizeof(data));
    _latestPersonMatteBytes = nil;
    _latestPersonMatteWidth = 0;
    _latestPersonMatteHeight = 0;

    if (!surface || !_ciContext) {
        if (error) {
            *error = [NSError errorWithDomain:@"com.cosmosfilm.paobeauty.vision"
                                         code:-1
                                     userInfo:@{NSLocalizedDescriptionKey: @"Input IOSurface is NULL."}];
        }
        [_stabilizer reset];
        return data;
    }

    CIImage *fullCI = [CIImage imageWithIOSurface:surface
                                          options:@{kCIImageColorSpace: NSNull.null}];
    CGRect fullExtent = fullCI.extent;
    if (CGRectIsEmpty(fullExtent) || !isfinite(fullExtent.size.width) || !isfinite(fullExtent.size.height)) {
        if (error) {
            *error = [NSError errorWithDomain:@"com.cosmosfilm.paobeauty.vision"
                                         code:-2
                                     userInfo:@{NSLocalizedDescriptionKey: @"Failed to materialize IOSurface into RGBA8 CGImage for Vision."}];
        }
        [_stabilizer reset];
        return data;
    }

    CIImage *stage1CI = fullCI;
    CGRect stage1Extent = fullExtent;
    CGFloat maxDim = MAX(fullExtent.size.width, fullExtent.size.height);
    if (maxDim > kPBVisionMaxDimension && maxDim > 0.0) {
        CGFloat scale = kPBVisionMaxDimension / maxDim;
        stage1CI = [fullCI imageByApplyingTransform:CGAffineTransformMakeScale(scale, scale)];
        stage1Extent = CGRectIntegral(stage1CI.extent);
    }

    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGImageRef cgImage = [_ciContext createCGImage:stage1CI
                                           fromRect:stage1Extent
                                             format:kCIFormatRGBA8
                                         colorSpace:srgb];
    if (!cgImage) {
        CGColorSpaceRelease(srgb);
        if (error) {
            *error = [NSError errorWithDomain:@"com.cosmosfilm.paobeauty.vision"
                                         code:-2
                                     userInfo:@{NSLocalizedDescriptionKey: @"Failed to materialize IOSurface into RGBA8 CGImage for Vision."}];
        }
        [_stabilizer reset];
        return data;
    }

    VNDetectFaceLandmarksRequest *request = [[VNDetectFaceLandmarksRequest alloc] init];
    request.revision = VNDetectFaceLandmarksRequestRevision3;
    request.constellation = VNRequestFaceLandmarksConstellation76Points;

    NSMutableArray<VNRequest *> *requests = [NSMutableArray arrayWithObject:request];
    VNGeneratePersonSegmentationRequest *segRequest = nil;
    if (generatePersonMatte) {
        segRequest = [[VNGeneratePersonSegmentationRequest alloc] init];
        segRequest.qualityLevel = VNGeneratePersonSegmentationRequestQualityLevelAccurate;
        segRequest.outputPixelFormat = kCVPixelFormatType_OneComponent8;
        [requests addObject:segRequest];
    }

    VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:cgImage
                                                                         orientation:kCGImagePropertyOrientationUp
                                                                             options:@{}];
    NSError *visionError = nil;
    BOOL ok = [handler performRequests:requests error:&visionError];
    CGImageRelease(cgImage);

    if (!ok) {
        CGColorSpaceRelease(srgb);
        if (error) {
            *error = visionError;
        }
        [_stabilizer reset];
        return data;
    }

    NSArray<VNFaceObservation *> *results = request.results;
    if (results.count == 0) {
        CGColorSpaceRelease(srgb);
        return [_stabilizer filterFace:data atTime:time enabled:stabilize];
    }

    VNFaceObservation *face = PBSelectPrimaryFace(results);
    if (!face) {
        CGColorSpaceRelease(srgb);
        return [_stabilizer filterFace:data atTime:time enabled:stabilize];
    }

    if (segRequest) {
        VNPixelBufferObservation *obs = segRequest.results.firstObject;
        CVPixelBufferRef pb = obs ? obs.pixelBuffer : NULL;
        if (pb) {
            CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
            size_t mw = CVPixelBufferGetWidth(pb);
            size_t mh = CVPixelBufferGetHeight(pb);
            size_t bpr = CVPixelBufferGetBytesPerRow(pb);
            const uint8_t *base = (const uint8_t *)CVPixelBufferGetBaseAddress(pb);
            if (base && mw > 0 && mh > 0 && bpr >= mw) {
                NSMutableData *buf = [NSMutableData dataWithLength:mw * mh];
                uint8_t *dst = (uint8_t *)buf.mutableBytes;
                for (size_t row = 0; row < mh; row++) {
                    memcpy(dst + row * mw, base + row * bpr, mw);
                }
                _latestPersonMatteBytes = buf;
                _latestPersonMatteWidth = mw;
                _latestPersonMatteHeight = mh;
            }
            CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
        }
    }

    CGRect stage1Box = face.boundingBox;
    PBFaceData rawStage1 = PBExtractFaceDataFromObservation(face, stage1Box);
    PBFaceData selectedRaw = rawStage1;
    BOOL havePlausible = NO;

    // Stage-2 high-res ROI refiner for small/medium/wide-shot faces (< 160px in Stage 1).
    // Eliminates Vision 180-degree landmark flips & box jumps with 0ms overhead on close-up A-roll.
    CGFloat stage1MinPx = MIN(stage1Box.size.width * stage1Extent.size.width,
                              stage1Box.size.height * stage1Extent.size.height);
    if (stage1MinPx < kPBVisionROIFaceMinPx) {
        CGFloat cx = fullExtent.origin.x + CGRectGetMidX(stage1Box) * fullExtent.size.width;
        CGFloat cy = fullExtent.origin.y + CGRectGetMidY(stage1Box) * fullExtent.size.height;
        CGFloat maxFullDim = MAX(fullExtent.size.width, fullExtent.size.height);
        CGFloat side = MAX(MAX(stage1Box.size.width * fullExtent.size.width,
                               stage1Box.size.height * fullExtent.size.height) * kPBVisionROIPadScale,
                           kPBVisionROIMinSidePx);
        side = MIN(side, maxFullDim);
        CGRect roiPx = CGRectIntersection(fullExtent,
                                          CGRectIntegral(CGRectMake(cx - side * 0.5, cy - side * 0.5, side, side)));
        if (roiPx.size.width >= 32.0 && roiPx.size.height >= 32.0) {
            CIImage *cropCI = [[fullCI imageByCroppingToRect:roiPx]
                               imageByApplyingTransform:CGAffineTransformMakeTranslation(-roiPx.origin.x, -roiPx.origin.y)];
            CGFloat roiScale = kPBVisionROITargetDim / MAX(roiPx.size.width, roiPx.size.height);
            cropCI = [cropCI imageByApplyingTransform:CGAffineTransformMakeScale(roiScale, roiScale)];
            CGRect roiScaledExtent = CGRectIntegral(cropCI.extent);
            CGImageRef cgRoi = [_ciContext createCGImage:cropCI
                                                fromRect:roiScaledExtent
                                                  format:kCIFormatRGBA8
                                              colorSpace:srgb];
            if (cgRoi) {
                VNDetectFaceLandmarksRequest *roiReq = [[VNDetectFaceLandmarksRequest alloc] init];
                roiReq.revision = VNDetectFaceLandmarksRequestRevision3;
                roiReq.constellation = VNRequestFaceLandmarksConstellation76Points;
                VNImageRequestHandler *roiHandler = [[VNImageRequestHandler alloc] initWithCGImage:cgRoi
                                                                                       orientation:kCGImagePropertyOrientationUp
                                                                                           options:@{}];
                BOOL roiOK = [roiHandler performRequests:@[roiReq] error:nil];
                CGImageRelease(cgRoi);

                if (roiOK && roiReq.results.count > 0) {
                    CGFloat targetCX = CGRectGetMidX(stage1Box);
                    CGFloat targetCY = CGRectGetMidY(stage1Box);
                    CGFloat maxDist = 0.55 * MAX(stage1Box.size.width, stage1Box.size.height);
                    VNFaceObservation *bestFace2 = nil;
                    CGRect bestMapped = CGRectZero;
                    CGFloat bestDist = 1e9;
                    for (VNFaceObservation *cand in roiReq.results) {
                        CGRect mb = PBMapROIBoxToFullNormalized(cand.boundingBox, roiPx, fullExtent);
                        CGFloat d = hypot(CGRectGetMidX(mb) - targetCX, CGRectGetMidY(mb) - targetCY);
                        if (d <= maxDist && d < bestDist) {
                            bestDist = d;
                            bestFace2 = cand;
                            bestMapped = mb;
                        }
                    }
                    if (bestFace2) {
                        PBFaceData refinedRaw = PBExtractFaceDataFromObservation(bestFace2, bestMapped);
                        PBFaceData refinedCheck = refinedRaw;
                        PBComputeDerivedFaceGeometry(&refinedCheck);
                        if (PBIsFaceLandmarksPlausible(&refinedCheck)) {
                            selectedRaw = refinedRaw;
                            havePlausible = YES;
                        }
                    }
                }
            }
        }
    }

    CGColorSpaceRelease(srgb);

    if (!havePlausible) {
        PBFaceData stage1Check = rawStage1;
        PBComputeDerivedFaceGeometry(&stage1Check);
        if (PBIsFaceLandmarksPlausible(&stage1Check)) {
            selectedRaw = rawStage1;
            havePlausible = YES;
        }
    }

    if (!havePlausible) {
        PBFaceData emptyData;
        memset(&emptyData, 0, sizeof(emptyData));
        return [_stabilizer filterFace:emptyData atTime:time enabled:stabilize];
    }

    // Apply 1-Euro temporal stabilization before computing derived anchors & smoothed contour
    PBFaceData stabilized = [_stabilizer filterFace:selectedRaw atTime:time enabled:stabilize];
    PBComputeDerivedFaceGeometry(&stabilized);
    if (stabilize && stabilized.hasFace) {
        stabilized.faceWeight *= _stabilizer.reacquireWeight;
    }
    return stabilized;
}

@end
