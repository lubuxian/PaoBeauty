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
        _stabilizer = [[PBOneEuroFilter alloc] initWithMinCutoff:1.2f beta:0.04f dCutoff:1.0f];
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

    if (!surface) {
        if (error) {
            *error = [NSError errorWithDomain:@"com.cosmosfilm.paobeauty.vision"
                                         code:-1
                                     userInfo:@{NSLocalizedDescriptionKey: @"Input IOSurface is NULL."}];
        }
        [_stabilizer reset];
        return data;
    }

    CGImageRef cgImage = [self createVisionCGImageFromIOSurface:surface];
    if (!cgImage) {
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
        segRequest.qualityLevel = VNGeneratePersonSegmentationRequestQualityLevelFast;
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
        if (error) {
            *error = visionError;
        }
        [_stabilizer reset];
        return data;
    }

    NSArray<VNFaceObservation *> *results = request.results;
    if (results.count == 0) {
        [_stabilizer reset];
        return data;
    }

    VNFaceObservation *face = PBSelectPrimaryFace(results);
    if (!face) {
        [_stabilizer reset];
        return data;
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

    CGRect box = face.boundingBox;
    data.hasFace = 1;
    data.confidence = face.confidence;
    data.yawRadians = face.yaw ? face.yaw.floatValue : 0.0f;
    data.rollRadians = face.roll ? face.roll.floatValue : 0.0f;
    data.boundingBoxUV = simd_make_float4((float)CGRectGetMinX(box),
                                          (float)(1.0 - CGRectGetMaxY(box)),
                                          (float)CGRectGetMaxX(box),
                                          (float)(1.0 - CGRectGetMinY(box)));

    VNFaceLandmarks2D *lm = face.landmarks;
    if (lm) {
        data.allPointCount = PBCopyRegion(lm.allPoints, box, data.allPoints, PB_MAX_ALL_POINTS);
        data.contourCount = PBCopyRegion(lm.faceContour, box, data.faceContour, PB_MAX_CONTOUR);
        data.leftEyebrowCount = PBCopyRegion(lm.leftEyebrow, box, data.leftEyebrow, PB_MAX_EYEBROW);
        data.rightEyebrowCount = PBCopyRegion(lm.rightEyebrow, box, data.rightEyebrow, PB_MAX_EYEBROW);
        data.leftEyeCount = PBCopyRegion(lm.leftEye, box, data.leftEye, PB_MAX_EYE);
        data.rightEyeCount = PBCopyRegion(lm.rightEye, box, data.rightEye, PB_MAX_EYE);
        data.noseCount = PBCopyRegion(lm.nose, box, data.nose, PB_MAX_NOSE);
        data.noseCrestCount = PBCopyRegion(lm.noseCrest, box, data.noseCrest, PB_MAX_NOSE_CREST);
        data.outerLipsCount = PBCopyRegion(lm.outerLips, box, data.outerLips, PB_MAX_OUTER_LIPS);
        data.innerLipsCount = PBCopyRegion(lm.innerLips, box, data.innerLips, PB_MAX_INNER_LIPS);

        if (lm.leftPupil && lm.leftPupil.pointCount > 0 &&
            lm.rightPupil && lm.rightPupil.pointCount > 0 &&
            lm.leftPupil.normalizedPoints && lm.rightPupil.normalizedPoints) {
            data.leftPupil = PBVisionPointToMetalUV(lm.leftPupil.normalizedPoints[0], box);
            data.rightPupil = PBVisionPointToMetalUV(lm.rightPupil.normalizedPoints[0], box);
            data.hasPupils = 1;
        }
    }

    // Apply 1-Euro temporal stabilization before computing derived anchors & smoothed contour
    PBFaceData stabilized = [_stabilizer filterFace:data atTime:time enabled:stabilize];
    PBComputeDerivedFaceGeometry(&stabilized);
    return stabilized;
}

@end
