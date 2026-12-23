#import "LGMetalRenderer.h"
#import "../config/LGConfig.h"

extern "C" {
extern const unsigned char kLGMetallibData[];
extern const unsigned int kLGMetallibLength;
}

@interface LGMetalRenderer ()
@property (nonatomic, strong) id<MTLRenderPipelineState> glassPipeline;
@property (nonatomic, strong) id<MTLRenderPipelineState> blurPipeline;
@property (nonatomic, strong) id<MTLRenderPipelineState> frostPipeline;
@property (nonatomic, strong) id<MTLTexture> fallbackEmptyTexture;
@end

@implementation LGMetalRenderer

+ (instancetype)sharedRenderer {
  static LGMetalRenderer *instance = nil;
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{
    instance = [[LGMetalRenderer alloc] init];
  });
  return instance;
}

- (instancetype)init {
  self = [super init];
  if (self) {
    _device = MTLCreateSystemDefaultDevice();
    if (_device) {
      _commandQueue = [_device newCommandQueue];
      [self setupPipelines];
      [self setupFallbackTexture];
    }
  }
  return self;
}

- (void)setupFallbackTexture {
  MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                width:1
                                                                               height:1
                                                                            mipmapped:NO];
  desc.usage = MTLTextureUsageShaderRead;
  _fallbackEmptyTexture = [_device newTextureWithDescriptor:desc];
  uint8_t zero[4] = {0, 0, 0, 0};
  [_fallbackEmptyTexture replaceRegion:MTLRegionMake2D(0, 0, 1, 1)
                           mipmapLevel:0
                             withBytes:zero
                           bytesPerRow:4];
}

- (id<MTLLibrary>)loadShaderLibrary {
  NSError *error = nil;
  if (kLGMetallibLength > 0) {
    dispatch_data_t data = dispatch_data_create(kLGMetallibData, kLGMetallibLength,
                                                dispatch_get_main_queue(), DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    id<MTLLibrary> embedded = [_device newLibraryWithData:data error:&error];
    if (embedded) {
      LG27DiagLog(@"Loaded embedded metallib (%u bytes)", kLGMetallibLength);
      return embedded;
    }
    LG27DiagLog(@"Embedded metallib failed: %@", error.localizedDescription);
  }

  NSString *bundlePath = [LGConfig resourceBundlePath];
  NSString *metallibPath = [bundlePath stringByAppendingPathComponent:@"LiquidGlass27.metallib"];
  if ([[NSFileManager defaultManager] fileExistsAtPath:metallibPath]) {
    NSURL *url = [NSURL fileURLWithPath:metallibPath];
    id<MTLLibrary> lib = [_device newLibraryWithURL:url error:&error];
    if (lib) {
      LG27DiagLog(@"Loaded bundle metallib: %@", metallibPath);
      return lib;
    }
  }

  NSBundle *selfBundle = [NSBundle bundleForClass:[self class]];
  NSString *localPath = [selfBundle pathForResource:@"LiquidGlass27" ofType:@"metallib"];
  if (localPath) {
    id<MTLLibrary> lib = [_device newLibraryWithURL:[NSURL fileURLWithPath:localPath] error:&error];
    if (lib) {
      LG27DiagLog(@"Loaded selfBundle metallib: %@", localPath);
      return lib;
    }
  }
  LG27DiagLog(@"CRITICAL: No metallib found!");
  return nil;
}

- (id<MTLRenderPipelineState>)pipelineWithLibrary:(id<MTLLibrary>)lib
                                     fragmentName:(NSString *)fragName {
  id<MTLFunction> vert = [lib newFunctionWithName:@"lgVertexPassthrough"];
  id<MTLFunction> frag = [lib newFunctionWithName:fragName];
  if (!vert || !frag) return nil;

  MTLRenderPipelineDescriptor *desc = [[MTLRenderPipelineDescriptor alloc] init];
  desc.vertexFunction = vert;
  desc.fragmentFunction = frag;
  desc.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
  desc.colorAttachments[0].blendingEnabled = NO;

  NSError *error = nil;
  return [_device newRenderPipelineStateWithDescriptor:desc error:&error];
}

- (void)setupPipelines {
  id<MTLLibrary> lib = [self loadShaderLibrary];
  if (!lib) return;
  _glassPipeline = [self pipelineWithLibrary:lib fragmentName:@"lgGlassFragment"];
  _blurPipeline = [self pipelineWithLibrary:lib fragmentName:@"lgBlurPyramidFragment"];
  _frostPipeline = [self pipelineWithLibrary:lib fragmentName:@"lgFrostFragment"];
  _isReady = (_glassPipeline != nil && _blurPipeline != nil && _frostPipeline != nil);
  LG27DiagLog(@"Metal pipelines ready=%d (glass=%d blur=%d frost=%d)",
              _isReady, _glassPipeline != nil, _blurPipeline != nil, _frostPipeline != nil);
}

- (nullable id<MTLTexture>)createMipmappedTextureWithWidth:(NSUInteger)width
                                                    height:(NSUInteger)height {
  if (!_device || width == 0 || height == 0) return nil;
  MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                width:width
                                                                               height:height
                                                                            mipmapped:YES];
  desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
  desc.storageMode = MTLStorageModeShared;
  return [_device newTextureWithDescriptor:desc];
}

- (void)generate13TapBlurPyramidForTexture:(id<MTLTexture>)texture
                             commandBuffer:(id<MTLCommandBuffer>)commandBuffer {
  if (!_blurPipeline || !texture || texture.mipmapLevelCount <= 1) return;

  NSUInteger levels = texture.mipmapLevelCount;
  for (NSUInteger dstLevel = 1; dstLevel < levels; ++dstLevel) {
    NSUInteger srcLevel = dstLevel - 1;
    NSUInteger srcW = MAX(1UL, texture.width >> srcLevel);
    NSUInteger srcH = MAX(1UL, texture.height >> srcLevel);

    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = texture;
    pass.colorAttachments[0].level = dstLevel;
    pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;

    id<MTLRenderCommandEncoder> enc = [commandBuffer renderCommandEncoderWithDescriptor:pass];
    if (!enc) break;

    LGBlurUniforms u{};
    u.texelSize = {1.0f / (float)srcW, 1.0f / (float)srcH};
    u.level = (float)srcLevel;

    [enc setRenderPipelineState:_blurPipeline];
    [enc setFragmentTexture:texture atIndex:0];
    [enc setFragmentBytes:&u length:sizeof(u) atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    [enc endEncoding];
  }
}

- (void)renderGlassWithUniforms:(const LGGlassUniforms *)uniforms
                        backdrop:(id<MTLTexture>)backdrop
                         content:(nullable id<MTLTexture>)content
                      toDrawable:(id<CAMetalDrawable>)drawable
                   commandBuffer:(id<MTLCommandBuffer>)commandBuffer {
  if (!_glassPipeline || !uniforms || !backdrop || !drawable) return;

  MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
  pass.colorAttachments[0].texture = drawable.texture;
  pass.colorAttachments[0].loadAction = MTLLoadActionClear;
  pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
  pass.colorAttachments[0].storeAction = MTLStoreActionStore;

  id<MTLRenderCommandEncoder> enc = [commandBuffer renderCommandEncoderWithDescriptor:pass];
  if (!enc) return;

  [enc setRenderPipelineState:_glassPipeline];
  [enc setFragmentTexture:backdrop atIndex:0];
  [enc setFragmentTexture:(content ?: _fallbackEmptyTexture) atIndex:1];
  [enc setFragmentBytes:uniforms length:sizeof(LGGlassUniforms) atIndex:0];
  [enc drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
  [enc endEncoding];
}

- (void)renderFrostWithUniforms:(const LGFrostUniforms *)uniforms
                        backdrop:(id<MTLTexture>)backdrop
                      toDrawable:(id<CAMetalDrawable>)drawable
                   commandBuffer:(id<MTLCommandBuffer>)commandBuffer {
  if (!_frostPipeline || !uniforms || !backdrop || !drawable) return;

  MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
  pass.colorAttachments[0].texture = drawable.texture;
  pass.colorAttachments[0].loadAction = MTLLoadActionClear;
  pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
  pass.colorAttachments[0].storeAction = MTLStoreActionStore;

  id<MTLRenderCommandEncoder> enc = [commandBuffer renderCommandEncoderWithDescriptor:pass];
  if (!enc) return;

  [enc setRenderPipelineState:_frostPipeline];
  [enc setFragmentTexture:backdrop atIndex:0];
  [enc setFragmentBytes:uniforms length:sizeof(LGFrostUniforms) atIndex:0];
  [enc drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
  [enc endEncoding];
}

@end
