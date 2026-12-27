#import "PBMetalRenderer.h"
#import <string.h>

@interface PBMetalDeviceState : NSObject
@property (nonatomic, strong) id<MTLDevice> device;
@property (nonatomic, strong) id<MTLCommandQueue> commandQueue;
@property (nonatomic, strong) id<MTLComputePipelineState> passthroughPipeline;
@property (nonatomic, strong) id<MTLComputePipelineState> warpAndMasksPipeline;
@property (nonatomic, strong) id<MTLComputePipelineState> bilateralHPipeline;
@property (nonatomic, strong) id<MTLComputePipelineState> bilateralVPipeline;
@property (nonatomic, strong) id<MTLComputePipelineState> compositePipeline;

// Reusable per-device intermediate textures
@property (nonatomic, strong, nullable) id<MTLTexture> warpedTex;
@property (nonatomic, strong, nullable) id<MTLTexture> maskTex;
@property (nonatomic, strong, nullable) id<MTLTexture> lowFreqTempTex;
@property (nonatomic, strong, nullable) id<MTLTexture> lowFreqTex;
@property (nonatomic, strong, nullable) id<MTLTexture> personMaskTex;
@property (nonatomic, strong, nullable) id<MTLTexture> fallbackMaskTex;
@property (nonatomic, assign) NSUInteger cachedWidth;
@property (nonatomic, assign) NSUInteger cachedHeight;
@property (nonatomic, assign) MTLPixelFormat cachedFormat;
@property (nonatomic, assign) NSUInteger cachedMatteWidth;
@property (nonatomic, assign) NSUInteger cachedMatteHeight;
@end

@implementation PBMetalDeviceState

- (id<MTLTexture>)ensureFallbackMaskTex {
    if (!_fallbackMaskTex) {
        MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm
                                                                                        width:1
                                                                                       height:1
                                                                                    mipmapped:NO];
        desc.storageMode = MTLStorageModeShared;
        desc.usage = MTLTextureUsageShaderRead;
        _fallbackMaskTex = [_device newTextureWithDescriptor:desc];
        uint8_t white = 255u;
        [_fallbackMaskTex replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:&white bytesPerRow:1];
    }
    return _fallbackMaskTex;
}

- (nullable id<MTLTexture>)updatePersonMaskWithBytes:(const void *)bytes
                                               width:(NSUInteger)width
                                              height:(NSUInteger)height {
    if (!bytes || width == 0 || height == 0) {
        return nil;
    }
    if (!_personMaskTex || _cachedMatteWidth != width || _cachedMatteHeight != height) {
        MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm
                                                                                        width:width
                                                                                       height:height
                                                                                    mipmapped:NO];
        desc.storageMode = MTLStorageModeShared;
        desc.usage = MTLTextureUsageShaderRead;
        _personMaskTex = [_device newTextureWithDescriptor:desc];
        _cachedMatteWidth = width;
        _cachedMatteHeight = height;
    }
    if (_personMaskTex) {
        [_personMaskTex replaceRegion:MTLRegionMake2D(0, 0, width, height)
                          mipmapLevel:0
                            withBytes:bytes
                          bytesPerRow:width];
    }
    return _personMaskTex;
}

- (BOOL)ensureIntermediateTexturesWithWidth:(NSUInteger)width
                                     height:(NSUInteger)height
                                pixelFormat:(MTLPixelFormat)pixelFormat
                                      error:(NSError * _Nullable * _Nullable)error {
    if (_warpedTex && _maskTex && _lowFreqTempTex && _lowFreqTex &&
        _cachedWidth == width && _cachedHeight == height && _cachedFormat == pixelFormat) {
        return YES;
    }

    MTLTextureDescriptor *fullDesc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:pixelFormat
                                                                                        width:width
                                                                                       height:height
                                                                                    mipmapped:NO];
    fullDesc.storageMode = MTLStorageModePrivate;
    fullDesc.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;

    MTLTextureDescriptor *maskDesc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                        width:width
                                                                                       height:height
                                                                                    mipmapped:NO];
    maskDesc.storageMode = MTLStorageModePrivate;
    maskDesc.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;

    NSUInteger hw = MAX((NSUInteger)1, (width + 1) / 2);
    NSUInteger hh = MAX((NSUInteger)1, (height + 1) / 2);
    MTLTextureDescriptor *halfDesc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:pixelFormat
                                                                                        width:hw
                                                                                       height:hh
                                                                                    mipmapped:NO];
    halfDesc.storageMode = MTLStorageModePrivate;
    halfDesc.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;

    _warpedTex = [_device newTextureWithDescriptor:fullDesc];
    _maskTex = [_device newTextureWithDescriptor:maskDesc];
    _lowFreqTempTex = [_device newTextureWithDescriptor:halfDesc];
    _lowFreqTex = [_device newTextureWithDescriptor:halfDesc];

    if (!_warpedTex || !_maskTex || !_lowFreqTempTex || !_lowFreqTex) {
        if (error) {
            *error = [NSError errorWithDomain:@"com.cosmosfilm.paobeauty.metal"
                                         code:-30
                                     userInfo:@{NSLocalizedDescriptionKey: @"Failed to allocate intermediate Metal textures."}];
        }
        return NO;
    }

    _cachedWidth = width;
    _cachedHeight = height;
    _cachedFormat = pixelFormat;
    return YES;
}

@end

@interface PBMetalRenderer ()
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, PBMetalDeviceState *> *deviceStates;
@end

@implementation PBMetalRenderer

- (instancetype)init {
    if ((self = [super init])) {
        _deviceStates = [NSMutableDictionary dictionary];
    }
    return self;
}

- (nullable id<MTLDevice>)deviceForRegistryID:(uint64_t)registryID {
    if (registryID != 0) {
        NSArray<id<MTLDevice>> *devices = MTLCopyAllDevices();
        for (id<MTLDevice> candidate in devices) {
            if (candidate.registryID == registryID) {
                return candidate;
            }
        }
    }
    return MTLCreateSystemDefaultDevice();
}

- (nullable NSString *)loadShaderSource:(NSError * _Nullable * _Nullable)error {
    NSMutableArray<NSString *> *candidatePaths = [NSMutableArray array];
    if (_shaderSourcePathOverride.length > 0) {
        [candidatePaths addObject:_shaderSourcePathOverride];
    }
    NSBundle *bundle = [NSBundle bundleForClass:[self class]];
    NSString *resourcePath = [bundle pathForResource:@"PaoBeauty" ofType:@"metal"];
    if (resourcePath.length > 0) {
        [candidatePaths addObject:resourcePath];
    }
    NSString *bundleMetal = [bundle.resourcePath stringByAppendingPathComponent:@"PaoBeauty.metal"];
    if (bundleMetal.length > 0) {
        [candidatePaths addObject:bundleMetal];
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *path in candidatePaths) {
        if ([fm fileExistsAtPath:path]) {
            return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:error];
        }
    }

    if (error) {
        *error = [NSError errorWithDomain:@"com.cosmosfilm.paobeauty.metal"
                                     code:-10
                                 userInfo:@{NSLocalizedDescriptionKey: @"PaoBeauty.metal shader source not found in bundle resources."}];
    }
    return nil;
}

static id<MTLComputePipelineState> _Nullable PBPipeline(id<MTLDevice> device,
                                                        id<MTLLibrary> library,
                                                        NSString *name,
                                                        NSError * _Nullable * _Nullable error) {
    id<MTLFunction> fn = [library newFunctionWithName:name];
    if (!fn) {
        if (error) {
            *error = [NSError errorWithDomain:@"com.cosmosfilm.paobeauty.metal"
                                         code:-4
                                     userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Metal kernel '%@' not found.", name]}];
        }
        return nil;
    }
    return [device newComputePipelineStateWithFunction:fn error:error];
}

- (nullable PBMetalDeviceState *)stateForRegistryID:(uint64_t)registryID
                                              error:(NSError * _Nullable * _Nullable)error {
    NSNumber *key = @(registryID);
    @synchronized (_deviceStates) {
        PBMetalDeviceState *cached = _deviceStates[key];
        if (cached) {
            return cached;
        }

        id<MTLDevice> device = [self deviceForRegistryID:registryID];
        if (!device) {
            if (error) {
                *error = [NSError errorWithDomain:@"com.cosmosfilm.paobeauty.metal"
                                             code:-1
                                         userInfo:@{NSLocalizedDescriptionKey: @"No Metal GPU device available."}];
            }
            return nil;
        }

        id<MTLCommandQueue> queue = [device newCommandQueue];
        if (!queue) {
            if (error) {
                *error = [NSError errorWithDomain:@"com.cosmosfilm.paobeauty.metal"
                                             code:-2
                                         userInfo:@{NSLocalizedDescriptionKey: @"Failed to create MTLCommandQueue."}];
            }
            return nil;
        }

        id<MTLLibrary> library = nil;
        if (_shaderSourcePathOverride.length == 0) {
            NSBundle *bundle = [NSBundle bundleForClass:[self class]];
            library = [device newDefaultLibraryWithBundle:bundle error:nil];
        }

        if (!library) {
            NSString *source = [self loadShaderSource:error];
            if (!source) {
                return nil;
            }
            MTLCompileOptions *opts = [[MTLCompileOptions alloc] init];
            opts.fastMathEnabled = YES;
            NSError *compileError = nil;
            library = [device newLibraryWithSource:source options:opts error:&compileError];
            if (!library) {
                if (error) {
                    *error = compileError ?: [NSError errorWithDomain:@"com.cosmosfilm.paobeauty.metal"
                                                                 code:-3
                                                             userInfo:@{NSLocalizedDescriptionKey: @"Failed to compile PaoBeauty.metal at runtime."}];
                }
                return nil;
            }
        }

        PBMetalDeviceState *state = [[PBMetalDeviceState alloc] init];
        state.device = device;
        state.commandQueue = queue;
        state.passthroughPipeline  = PBPipeline(device, library, @"pb_passthrough", error);
        if (!state.passthroughPipeline) return nil;
        state.warpAndMasksPipeline = PBPipeline(device, library, @"pb_warp_and_masks", error);
        if (!state.warpAndMasksPipeline) return nil;
        state.bilateralHPipeline   = PBPipeline(device, library, @"pb_bilateral_h", error);
        if (!state.bilateralHPipeline) return nil;
        state.bilateralVPipeline   = PBPipeline(device, library, @"pb_bilateral_v", error);
        if (!state.bilateralVPipeline) return nil;
        state.compositePipeline    = PBPipeline(device, library, @"pb_beauty_composite", error);
        if (!state.compositePipeline) return nil;

        _deviceStates[key] = state;
        return state;
    }
}

static void PBDispatch2D(id<MTLComputeCommandEncoder> enc,
                         id<MTLComputePipelineState> pipeline,
                         NSUInteger width,
                         NSUInteger height) {
    NSUInteger tw = MAX((NSUInteger)1, pipeline.threadExecutionWidth);
    NSUInteger th = MAX((NSUInteger)1, pipeline.maxTotalThreadsPerThreadgroup / tw);
    [enc dispatchThreads:MTLSizeMake(width, height, 1)
   threadsPerThreadgroup:MTLSizeMake(tw, th, 1)];
}

- (BOOL)renderFromTexture:(id<MTLTexture>)inputTexture
                toTexture:(id<MTLTexture>)outputTexture
         deviceRegistryID:(uint64_t)registryID
                   params:(PBBeautyParams)params
                     face:(const PBFaceData *)face
                    error:(NSError * _Nullable * _Nullable)error {
    return [self renderFromTexture:inputTexture
                         toTexture:outputTexture
                  deviceRegistryID:registryID
                            params:params
                              face:face
                  personMatteBytes:NULL
                        matteWidth:0
                       matteHeight:0
                             error:error];
}

- (BOOL)renderFromTexture:(id<MTLTexture>)inputTexture
                toTexture:(id<MTLTexture>)outputTexture
         deviceRegistryID:(uint64_t)registryID
                   params:(PBBeautyParams)params
                     face:(const PBFaceData *)face
         personMatteBytes:(nullable const void *)personMatteBytes
               matteWidth:(NSUInteger)matteWidth
              matteHeight:(NSUInteger)matteHeight
                    error:(NSError * _Nullable * _Nullable)error {
    return [self renderFromTexture:inputTexture
                         toTexture:outputTexture
                  deviceRegistryID:registryID
                            params:params
                              face:face
                  personMatteBytes:personMatteBytes
                        matteWidth:matteWidth
                       matteHeight:matteHeight
                           mapping:PBTextureMappingIdentity(inputTexture.width, inputTexture.height)
                             error:error];
}

- (BOOL)renderFromTexture:(id<MTLTexture>)inputTexture
                toTexture:(id<MTLTexture>)outputTexture
         deviceRegistryID:(uint64_t)registryID
                   params:(PBBeautyParams)params
                     face:(const PBFaceData *)face
         personMatteBytes:(nullable const void *)personMatteBytes
               matteWidth:(NSUInteger)matteWidth
              matteHeight:(NSUInteger)matteHeight
                  mapping:(PBTextureMapping)mapping
                    error:(NSError * _Nullable * _Nullable)error {
    if (!inputTexture || !outputTexture) {
        if (error) {
            *error = [NSError errorWithDomain:@"com.cosmosfilm.paobeauty.metal"
                                         code:-20
                                     userInfo:@{NSLocalizedDescriptionKey: @"Input or output MTLTexture is nil."}];
        }
        return NO;
    }

    PBMetalDeviceState *state = [self stateForRegistryID:registryID error:error];
    if (!state) {
        return NO;
    }

    const NSUInteger srcW = inputTexture.width;
    const NSUInteger srcH = inputTexture.height;
    const NSUInteger dstW = outputTexture.width;
    const NSUInteger dstH = outputTexture.height;
    if (srcW == 0 || srcH == 0 || dstW == 0 || dstH == 0) {
        return YES;
    }

    PBFaceData localFace;
    if (face) {
        localFace = *face;
    } else {
        memset(&localFace, 0, sizeof(localFace));
    }

    _Static_assert(sizeof(PBMetalUniforms) == 160, "PBMetalUniforms size must be 160 bytes");
    PBMetalUniforms uniforms;
    memset(&uniforms, 0, sizeof(uniforms));
    uniforms.width = (uint32_t)srcW;
    uniforms.height = (uint32_t)srcH;
    uniforms.debugView = params.debugView;
    uniforms.hasFace = localFace.hasFace;
    uniforms.skinSmooth = params.skinSmooth / 100.0f;
    uniforms.darkCircle = params.darkCircle / 100.0f;
    uniforms.whitening = params.whitening / 100.0f;
    uniforms.teethWhiten = params.teethWhiten / 100.0f;
    uniforms.smoothContour = params.smoothContour / 100.0f;
    uniforms.smallFace = params.smallFace / 100.0f;
    uniforms.slimFace = params.slimFace / 100.0f;
    uniforms.narrowFace = params.narrowFace / 50.0f;
    uniforms.jawline = params.jawline / 100.0f;
    uniforms.jawbone = params.jawbone / 100.0f;
    uniforms.cheekbone = params.cheekbone / 100.0f;
    uniforms.shortFace = params.shortFace / 100.0f;
    uniforms.vFace = params.vFace / 100.0f;
    uniforms.chinLength = params.chinLength / 50.0f;
    uniforms.lowerCourt = params.lowerCourt / 50.0f;
    uniforms.midCourt = params.midCourt / 50.0f;
    uniforms.upperCourt = params.upperCourt / 50.0f;
    uniforms.hairline = params.hairline / 50.0f;
    uniforms.bigEye = params.bigEye / 100.0f;
    uniforms.maskExpand = params.maskExpand / 100.0f;
    uniforms.maskFeather = params.maskFeather / 100.0f;
    uniforms.aspectRatio = (float)srcW / (float)srcH;
    uniforms.faceWeight = localFace.hasFace ? localFace.faceWeight : 0.0f;
    uniforms.dstWidth = (uint32_t)dstW;
    uniforms.dstHeight = (uint32_t)dstH;
    uniforms.dstOriginUV = mapping.dstOriginUV;
    uniforms.dstStepU = mapping.dstStepU;
    uniforms.dstStepV = mapping.dstStepV;
    float faceWidthHalfPx = localFace.hasFace
        ? (localFace.faceWidth * (float)srcW * 0.5f)
        : ((float)srcW * 0.12f);
    float bilateralStep = fminf(2.4f, fmaxf(1.0f, faceWidthHalfPx / 115.0f));
    uniforms.reservedF2 = simd_make_float2(bilateralStep, 0.0f);

    id<MTLCommandBuffer> cmd = [state.commandQueue commandBuffer];
    cmd.label = @"PaoBeauty Render";

    if (!PBBeautyParamsNeedsProcessing(params)) {
        id<MTLComputeCommandEncoder> enc = [cmd computeCommandEncoder];
        [enc setComputePipelineState:state.passthroughPipeline];
        [enc setTexture:inputTexture atIndex:0];
        [enc setTexture:outputTexture atIndex:1];
        [enc setBytes:&uniforms length:sizeof(uniforms) atIndex:0];
        PBDispatch2D(enc, state.passthroughPipeline, dstW, dstH);
        [enc endEncoding];
    } else {
        @synchronized (state) {
            MTLPixelFormat fmt = inputTexture.pixelFormat;
            if (![state ensureIntermediateTexturesWithWidth:srcW height:srcH pixelFormat:fmt error:error]) {
                return NO;
            }

            id<MTLTexture> personTex = nil;
            if (personMatteBytes && matteWidth > 0 && matteHeight > 0) {
                personTex = [state updatePersonMaskWithBytes:personMatteBytes width:matteWidth height:matteHeight];
            }
            if (personTex) {
                uniforms.hasPersonMask = 1u;
            } else {
                uniforms.hasPersonMask = 0u;
                personTex = [state ensureFallbackMaskTex];
            }

            // Pass 1: inverse UV warp + warp-aligned 4-channel mask (in source space)
            id<MTLComputeCommandEncoder> enc = [cmd computeCommandEncoder];
            [enc setComputePipelineState:state.warpAndMasksPipeline];
            [enc setTexture:inputTexture atIndex:0];
            [enc setTexture:state.warpedTex atIndex:1];
            [enc setTexture:state.maskTex atIndex:2];
            [enc setTexture:personTex atIndex:3];
            [enc setBytes:&uniforms length:sizeof(uniforms) atIndex:0];
            [enc setBytes:&localFace length:sizeof(localFace) atIndex:1];
            PBDispatch2D(enc, state.warpAndMasksPipeline, srcW, srcH);

            id<MTLTexture> lowTexForComposite = state.warpedTex;
            if (PBBeautyParamsNeedsSkinPass(params)) {
                NSUInteger hw = state.lowFreqTex.width;
                NSUInteger hh = state.lowFreqTex.height;

                // Pass 2a: half-res horizontal bilateral filter
                [enc setComputePipelineState:state.bilateralHPipeline];
                [enc setTexture:state.warpedTex atIndex:0];
                [enc setTexture:state.lowFreqTempTex atIndex:1];
                [enc setBytes:&uniforms length:sizeof(uniforms) atIndex:0];
                PBDispatch2D(enc, state.bilateralHPipeline, hw, hh);

                // Pass 2b: half-res vertical bilateral filter
                [enc setComputePipelineState:state.bilateralVPipeline];
                [enc setTexture:state.lowFreqTempTex atIndex:0];
                [enc setTexture:state.lowFreqTex atIndex:1];
                [enc setBytes:&uniforms length:sizeof(uniforms) atIndex:0];
                PBDispatch2D(enc, state.bilateralVPipeline, hw, hh);

                lowTexForComposite = state.lowFreqTex;
            }

            // Pass 3: frequency-separation composite + dark circles + whitening + teeth + debug overlay (full dst space)
            [enc setComputePipelineState:state.compositePipeline];
            [enc setTexture:state.warpedTex atIndex:0];
            [enc setTexture:lowTexForComposite atIndex:1];
            [enc setTexture:state.maskTex atIndex:2];
            [enc setTexture:outputTexture atIndex:3];
            [enc setBytes:&uniforms length:sizeof(uniforms) atIndex:0];
            [enc setBytes:&localFace length:sizeof(localFace) atIndex:1];
            PBDispatch2D(enc, state.compositePipeline, dstW, dstH);
            [enc endEncoding];

            [cmd commit];
            [cmd waitUntilCompleted];
        }

        if (cmd.status == MTLCommandBufferStatusError) {
            if (error) {
                *error = cmd.error ?: [NSError errorWithDomain:@"com.cosmosfilm.paobeauty.metal"
                                                          code:-22
                                                      userInfo:@{NSLocalizedDescriptionKey: @"Metal command buffer execution failed."}];
            }
            return NO;
        }
        return YES;
    }

    [cmd commit];
    [cmd waitUntilCompleted];

    if (cmd.status == MTLCommandBufferStatusError) {
        if (error) {
            *error = cmd.error ?: [NSError errorWithDomain:@"com.cosmosfilm.paobeauty.metal"
                                                      code:-22
                                                  userInfo:@{NSLocalizedDescriptionKey: @"Metal command buffer execution failed."}];
        }
        return NO;
    }
    return YES;
}

@end
