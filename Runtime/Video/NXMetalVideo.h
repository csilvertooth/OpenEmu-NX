// Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
#pragma once
#import <Foundation/Foundation.h>
#import <MetalKit/MetalKit.h>
NS_ASSUME_NONNULL_BEGIN
/// Owned, packed little-endian RGB565 pixels; independent of the emulator's next step.
@interface NXVideoFrame:NSObject
@property(nonatomic,readonly) NSData *pixels;
@property(nonatomic,readonly) NSUInteger width,height;
+ (nullable instancetype)frameWithPixels:(const uint16_t *)pixels width:(NSUInteger)width height:(NSUInteger)height pitch:(NSUInteger)pitch;
@end
typedef NS_ENUM(NSInteger,NXVideoScaleMode){NXVideoScaleFit=0,NXVideoScaleInteger=1,NXVideoScaleFill=2,NXVideoScaleStretch=3};
typedef NS_ENUM(NSInteger,NXVideoShader){NXVideoShaderSharp=0,NXVideoShaderScanlines=1,NXVideoShaderCRT=2};
typedef struct {double width,height;} NXVideoLayout;
FOUNDATION_EXPORT NXVideoLayout NXVideoCalculateLayout(NSUInteger width,NSUInteger height,NSUInteger targetWidth,NSUInteger targetHeight,NXVideoScaleMode mode,double zoom,double aspect);
/// Shared Apple renderer. Pixel conversion, nearest sampling and letterboxing run on Metal.
@interface NXMetalVideoRenderer:NSObject
@property(nonatomic,readonly,nullable) NSString *failure;
@property(nonatomic) NXVideoScaleMode scaleMode;
@property(nonatomic) NXVideoShader shader;
@property(nonatomic) double zoom,displayAspect,shaderStrength;
@property(nonatomic,readonly) NSDictionary<NSString *,NSNumber *> *statistics;
- (nullable instancetype)initWithDevice:(id<MTLDevice>)device error:(NSError * _Nullable * _Nullable)error;
- (nullable id<MTLCommandBuffer>)renderFrame:(NXVideoFrame *)frame toTexture:(id<MTLTexture>)target drawable:(nullable id<CAMetalDrawable>)drawable;
@end
@interface NXMetalVideoView:MTKView<MTKViewDelegate>
@property(nonatomic,strong,nullable) NXVideoFrame *videoFrame;
@property(nonatomic) NXVideoScaleMode scaleMode;
@property(nonatomic) NXVideoShader shader;
@property(nonatomic) double zoom,displayAspect,shaderStrength;
@property(nonatomic,readonly) NSDictionary<NSString *,NSNumber *> *videoStatistics;
@property(nonatomic,readonly,nullable) NSString *rendererFailure;
- (void)didEncodeVideoFrame; // subclass timing hook; no emulation or input work here
@end
NS_ASSUME_NONNULL_END
