#ifndef PAOBEAUTY_METAL_RENDERER_H
#define PAOBEAUTY_METAL_RENDERER_H

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import "PBParameters.h"
#import "PBFaceTypes.h"

NS_ASSUME_NONNULL_BEGIN

typedef struct PBTextureMapping {
    simd_float2 dstOriginUV;
    simd_float2 dstStepU;
    simd_float2 dstStepV;
} PBTextureMapping;

static inline PBTextureMapping PBTextureMappingIdentity(NSUInteger srcWidth, NSUInteger srcHeight) {
    PBTextureMapping m;
    m.dstOriginUV = simd_make_float2(0.0f, 0.0f);
    m.dstStepU = simd_make_float2(srcWidth > 0 ? (1.0f / (float)srcWidth) : 0.0f, 0.0f);
    m.dstStepV = simd_make_float2(0.0f, srcHeight > 0 ? (1.0f / (float)srcHeight) : 0.0f);
    return m;
}

@interface PBMetalRenderer : NSObject

// Optional override path for loading PaoBeauty.metal during offline unit tests.
@property (nonatomic, copy, nullable) NSString *shaderSourcePathOverride;

- (nullable id<MTLDevice>)deviceForRegistryID:(uint64_t)registryID;

- (BOOL)renderFromTexture:(id<MTLTexture>)inputTexture
                toTexture:(id<MTLTexture>)outputTexture
         deviceRegistryID:(uint64_t)registryID
                   params:(PBBeautyParams)params
                     face:(const PBFaceData *)face
                    error:(NSError * _Nullable * _Nullable)error;

- (BOOL)renderFromTexture:(id<MTLTexture>)inputTexture
                toTexture:(id<MTLTexture>)outputTexture
         deviceRegistryID:(uint64_t)registryID
                   params:(PBBeautyParams)params
                     face:(const PBFaceData *)face
         personMatteBytes:(nullable const void *)personMatteBytes
               matteWidth:(NSUInteger)matteWidth
              matteHeight:(NSUInteger)matteHeight
                    error:(NSError * _Nullable * _Nullable)error;

- (BOOL)renderFromTexture:(id<MTLTexture>)inputTexture
                toTexture:(id<MTLTexture>)outputTexture
         deviceRegistryID:(uint64_t)registryID
                   params:(PBBeautyParams)params
                     face:(const PBFaceData *)face
         personMatteBytes:(nullable const void *)personMatteBytes
               matteWidth:(NSUInteger)matteWidth
              matteHeight:(NSUInteger)matteHeight
                  mapping:(PBTextureMapping)mapping
                    error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END

#endif /* PAOBEAUTY_METAL_RENDERER_H */
