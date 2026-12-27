#ifndef PAOBEAUTY_FXPLUG_SDK_H
#define PAOBEAUTY_FXPLUG_SDK_H

#import <Foundation/Foundation.h>
#import <CoreMedia/CoreMedia.h>
#import <IOSurface/IOSurface.h>
#import <IOSurface/IOSurfaceObjC.h>
#import <Metal/Metal.h>
#import <CoreGraphics/CoreGraphics.h>
#import <PluginManager/PROAPIAccessing.h>

NS_ASSUME_NONNULL_BEGIN

// Minimal clean-room ABI bridge declarations verified against FxPlug.framework (4.3.6)
// bundled inside Final Cut Pro 13.0.1. When the official FxPlug SDK is installed at
// /Library/Developer/SDKs/FxPlug.sdk, the build script uses Apple's headers instead.

extern NSString * const FxPlugErrorDomain;

#define kFxPropertyKey_MayRemapTime               @"MayRemapTime"
#define kFxPropertyKey_PixelTransformSupport      @"PixelTransformSupport"
#define kFxPropertyKey_NeedsFullBuffer            @"NeedsFullBuffer"
#define kFxPropertyKey_VariesWhenParamsAreStatic  @"VariesWhenParamsAreStatic"
#define kFxPropertyKey_ChangesOutputSize          @"ChangesOutputSize"
#define kFxPropertyKey_DesiredProcessingColorInfo @"DesiredProcessingColorInfo"

typedef struct FxRect {
    int32_t left;
    int32_t bottom;
    int32_t right;
    int32_t top;
} FxRect;

typedef NSInteger FxQuality;
enum {
    kFxQuality_LOW    = 0,
    kFxQuality_MEDIUM = 1,
    kFxQuality_HIGH   = 2
};

typedef NSUInteger FxImageOrigin;
enum {
    kFxImageOrigin_BOTTOM_LEFT = 0,
    kFxImageOrigin_TOP_LEFT    = 2
};

typedef NSInteger FxImageColorInfo;
enum {
    kFxImageColorInfo_RGB_LINEAR      = 0,
    kFxImageColorInfo_RGB_GAMMA_VIDEO = 2
};

typedef NSInteger FxPixelTransform;
enum {
    kFxPixelTransform_None           = 0,
    kFxPixelTransform_ScaleTranslate = 6,
    kFxPixelTransform_Full           = 7
};

typedef uint32_t FxParameterFlags;
enum {
    kFxParameterFlag_DEFAULT        = 0,
    kFxParameterFlag_NOT_ANIMATABLE = (1u << 0),
    kFxParameterFlag_HIDDEN         = (1u << 1),
    kFxParameterFlag_DISABLED       = (1u << 2),
    kFxParameterFlag_COLLAPSED      = (1u << 3)
};

enum {
    kFxError_NoError          = 0,
    kFxError_APIUnavailable   = 100001,
    kFxError_InvalidParameter = 100003
};

typedef double FxMatrix44Data[4][4];

@interface FxMatrix44 : NSObject
- (FxMatrix44Data *)matrix;
- (CGPoint)transform2DPoint:(CGPoint)point;
@end

@interface FxImageTile : NSObject
@property (nonatomic, readonly) FxRect tilePixelBounds;
@property (nonatomic, readonly) FxRect imagePixelBounds;
@property (nonatomic, readonly, nullable) FxMatrix44 *pixelTransform;
@property (nonatomic, readonly, nullable) FxMatrix44 *inversePixelTransform;
@property (nonatomic, readonly, nullable) IOSurface *ioSurface;
@property (nonatomic, readonly) uint64_t deviceRegistryID;
@property (nonatomic, readonly) FxImageOrigin imageOrigin;
@property (nonatomic, readonly, nullable) CGColorSpaceRef colorSpace;
@property (nonatomic, readonly) double scaleX;
@property (nonatomic, readonly) double scaleY;
@property (nonatomic, readonly) double pixelAspect;
- (nullable id<MTLTexture>)metalTextureForDevice:(id<MTLDevice>)device;
@end

@interface FxPrincipal : NSObject
+ (void)startServicePrincipal;
@end

@protocol FxParameterCreationAPI_v5 <NSObject>
- (BOOL)startParameterSubGroup:(NSString *)name
                   parameterID:(UInt32)parameterID
                parameterFlags:(FxParameterFlags)flags;
- (BOOL)endParameterSubGroup;
- (BOOL)addFloatSliderWithName:(NSString *)name
                   parameterID:(UInt32)parameterID
                  defaultValue:(double)defaultValue
                  parameterMin:(double)parameterMin
                  parameterMax:(double)parameterMax
                     sliderMin:(double)sliderMin
                     sliderMax:(double)sliderMax
                         delta:(double)delta
                parameterFlags:(FxParameterFlags)flags;
- (BOOL)addToggleButtonWithName:(NSString *)name
                    parameterID:(UInt32)parameterID
                   defaultValue:(BOOL)defaultValue
                 parameterFlags:(FxParameterFlags)flags;
- (BOOL)addPopupMenuWithName:(NSString *)name
                 parameterID:(UInt32)parameterID
                defaultValue:(UInt32)defaultValue
                 menuEntries:(NSArray<NSString *> *)entries
              parameterFlags:(FxParameterFlags)flags;
- (BOOL)addStringParameterWithName:(NSString *)name
                       parameterID:(UInt32)parameterID
                      defaultValue:(NSString *)defaultValue
                    parameterFlags:(FxParameterFlags)flags;
- (BOOL)addPushButtonWithName:(NSString *)name
                  parameterID:(UInt32)parameterID
                     selector:(SEL)selector
               parameterFlags:(FxParameterFlags)flags;
@end

@protocol FxParameterSettingAPI_v5 <NSObject>
- (BOOL)setStringParameterValue:(NSString *)value
                    toParameter:(UInt32)parameterID;
@end

@protocol FxCustomParameterActionAPI_v4 <NSObject>
- (void)startAction:(id)sender;
- (void)endAction:(id)sender;
- (CMTime)currentTime;
@end

@protocol FxParameterRetrievalAPI_v6 <NSObject>
- (BOOL)getFloatValue:(double *)value
        fromParameter:(UInt32)parameterID
               atTime:(CMTime)time;
- (BOOL)getIntValue:(int *)value
      fromParameter:(UInt32)parameterID
             atTime:(CMTime)time;
- (BOOL)getBoolValue:(BOOL *)value
       fromParameter:(UInt32)parameterID
              atTime:(CMTime)time;
@end

@protocol FxBaseEffect <NSObject>
- (nullable instancetype)initWithAPIManager:(id<PROAPIAccessing>)newApiManager;
- (BOOL)properties:(NSDictionary * _Nullable * _Nonnull)properties
             error:(NSError * _Nullable * _Nullable)error;
- (BOOL)addParametersWithError:(NSError * _Nullable * _Nullable)error;
@end

@protocol FxTileableEffect <FxBaseEffect>
- (BOOL)pluginState:(NSData * _Nullable * _Nonnull)pluginState
             atTime:(CMTime)renderTime
            quality:(FxQuality)qualityLevel
              error:(NSError * _Nullable * _Nullable)error;
- (BOOL)destinationImageRect:(FxRect *)destinationImageRect
                sourceImages:(NSArray<FxImageTile *> *)sourceImages
            destinationImage:(FxImageTile *)destinationImage
                 pluginState:(nullable NSData *)pluginState
                      atTime:(CMTime)renderTime
                       error:(NSError * _Nullable * _Nullable)outError;
- (BOOL)sourceTileRect:(FxRect *)sourceTileRect
      sourceImageIndex:(NSUInteger)sourceImageIndex
          sourceImages:(NSArray<FxImageTile *> *)sourceImages
   destinationTileRect:(FxRect)destinationTileRect
      destinationImage:(FxImageTile *)destinationImage
           pluginState:(nullable NSData *)pluginState
                atTime:(CMTime)renderTime
                 error:(NSError * _Nullable * _Nullable)outError;
- (BOOL)renderDestinationImage:(FxImageTile *)destinationImage
                  sourceImages:(NSArray<FxImageTile *> *)sourceImages
                   pluginState:(nullable NSData *)pluginState
                        atTime:(CMTime)renderTime
                         error:(NSError * _Nullable * _Nullable)outError;
@optional
- (BOOL)parameterChanged:(UInt32)paramID
                  atTime:(CMTime)time
                   error:(NSError * _Nullable * _Nullable)error;
@end

NS_ASSUME_NONNULL_END

#endif /* PAOBEAUTY_FXPLUG_SDK_H */
