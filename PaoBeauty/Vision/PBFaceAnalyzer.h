#ifndef PAOBEAUTY_FACE_ANALYZER_H
#define PAOBEAUTY_FACE_ANALYZER_H

#import <Foundation/Foundation.h>
#import <CoreMedia/CoreMedia.h>
#import <IOSurface/IOSurface.h>
#import "PBFaceTypes.h"

NS_ASSUME_NONNULL_BEGIN

// Abstract face analysis protocol.
// Current implementation uses Apple Vision (PBVisionFaceAnalyzer) + 1-Euro Filter.
// Future optional Phase 4 can plug in a lightweight local CoreML Face Parsing model
// without modifying the Metal renderer or FxPlug plugin shell.
@protocol PBFaceAnalyzer <NSObject>

- (PBFaceData)analyzeIOSurface:(IOSurfaceRef)surface
                        atTime:(CMTime)time
           enableStabilization:(BOOL)stabilize
                         error:(NSError * _Nullable * _Nullable)error;

- (void)resetTemporalState;

@optional
@property (nonatomic, readonly, nullable) NSData *latestPersonMatteBytes;
@property (nonatomic, readonly) NSUInteger latestPersonMatteWidth;
@property (nonatomic, readonly) NSUInteger latestPersonMatteHeight;

- (PBFaceData)analyzeIOSurface:(IOSurfaceRef)surface
                        atTime:(CMTime)time
           enableStabilization:(BOOL)stabilize
           generatePersonMatte:(BOOL)generatePersonMatte
                         error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END

#endif /* PAOBEAUTY_FACE_ANALYZER_H */
