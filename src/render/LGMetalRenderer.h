#pragma once

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#include "../core/shaders/LGShaderTypes.h"

NS_ASSUME_NONNULL_BEGIN

@interface LGMetalRenderer : NSObject

@property (nonatomic, strong, readonly, nullable) id<MTLDevice> device;
@property (nonatomic, strong, readonly, nullable) id<MTLCommandQueue> commandQueue;
@property (nonatomic, assign, readonly) BOOL isReady;

+ (instancetype)sharedRenderer;

- (nullable id<MTLTexture>)createMipmappedTextureWithWidth:(NSUInteger)width
                                                    height:(NSUInteger)height;

- (void)generate13TapBlurPyramidForTexture:(id<MTLTexture>)texture
                             commandBuffer:(id<MTLCommandBuffer>)commandBuffer;

- (void)renderGlassWithUniforms:(const LGGlassUniforms *)uniforms
                        backdrop:(id<MTLTexture>)backdrop
                         content:(nullable id<MTLTexture>)content
                      toDrawable:(id<CAMetalDrawable>)drawable
                   commandBuffer:(id<MTLCommandBuffer>)commandBuffer;

- (void)renderFrostWithUniforms:(const LGFrostUniforms *)uniforms
                        backdrop:(id<MTLTexture>)backdrop
                      toDrawable:(id<CAMetalDrawable>)drawable
                   commandBuffer:(id<MTLCommandBuffer>)commandBuffer;

@end

NS_ASSUME_NONNULL_END
