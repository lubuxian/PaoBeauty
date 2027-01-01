#ifndef PAOBEAUTY_ONE_EURO_FILTER_H
#define PAOBEAUTY_ONE_EURO_FILTER_H

#import <Foundation/Foundation.h>
#import <CoreMedia/CoreMedia.h>
#import "PBFaceTypes.h"

NS_ASSUME_NONNULL_BEGIN

// 1-Euro Filter for temporal stabilization of normalized face landmarks.
// Keyed on CMTime: automatically resets on scrubbing jumps (|dt| > 0.15s),
// backward seeks, or large face jumps (> 0.25 normalized units).
@interface PBOneEuroFilter : NSObject

@property (nonatomic, assign) float minCutoff; // default 1.2 Hz
@property (nonatomic, assign) float beta;      // default 0.04
@property (nonatomic, assign) float dCutoff;   // default 1.0 Hz

@property (nonatomic, readonly) BOOL hasState;
@property (nonatomic, readonly) NSUInteger resetCount;
@property (nonatomic, readonly) float reacquireWeight;

- (instancetype)initWithMinCutoff:(float)minCutoff
                             beta:(float)beta
                          dCutoff:(float)dCutoff;

- (PBFaceData)filterFace:(PBFaceData)raw
                  atTime:(CMTime)time
                 enabled:(BOOL)enabled;

- (void)reset;

@end

NS_ASSUME_NONNULL_END

#endif /* PAOBEAUTY_ONE_EURO_FILTER_H */
