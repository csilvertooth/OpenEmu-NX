// Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
// Included once by the shared game-session implementation on each Apple platform.
#import "NXMetalVideo.h"
#import <TargetConditionals.h>
#include <atomic>
#include <cmath>
#import <simd/simd.h>
NXVideoLayout NXVideoCalculateLayout(NSUInteger width,NSUInteger height,NSUInteger tw,NSUInteger th,NXVideoScaleMode mode,double zoom,double aspect){
 if(!width || !height || !tw || !th)return {0,0};
 zoom=std::isfinite(zoom) ? fmax(1,fmin(1.5,zoom)):1;
 double a=(std::isfinite(aspect)&&aspect>0.1&&aspect<10) ? aspect:double(width)/height;
 double w=height*a,h=height;
 if(mode==NXVideoScaleStretch)return {double(tw)*zoom,double(th)*zoom};
 if(mode==NXVideoScaleInteger){double scale=fmin(double(tw)/width,double(th)/height);scale=scale>=1 ? floor(floor(scale)*zoom):scale*zoom;return {width*scale,height*scale};}
 double scale=mode==NXVideoScaleFill ? fmax(tw/w,th/h):fmin(tw/w,th/h);
 return {w*scale*zoom,h*scale*zoom};
}
struct NXVideoUniforms {simd_float2 scale;uint32_t effect;float strength;};
@implementation NXVideoFrame
+ (instancetype)frameWithPixels:(const uint16_t *)pixels width:(NSUInteger)width height:(NSUInteger)height pitch:(NSUInteger)pitch {
 if(!pixels || !width || !height || width>4096 || height>4096 || pitch<width || pitch>8192)return nil;
 NSMutableData *copy=[NSMutableData dataWithLength:width*height*2];
 for(NSUInteger y=0;y<height;y++)memcpy((uint8_t*)copy.mutableBytes+y*width*2,pixels+y*pitch,width*2);
 NXVideoFrame *frame=[NXVideoFrame new];frame->_width=width;frame->_height=height;frame->_pixels=copy;return frame;
}
@end
@implementation NXMetalVideoRenderer {
 id<MTLDevice> _device;id<MTLCommandQueue> _queue;id<MTLRenderPipelineState> _pipeline;
 id<MTLTexture> _textures[3];NSUInteger _next;dispatch_semaphore_t _available;
 std::atomic<uint64_t> _presented,_dropped,_gpuNS,_maxGPUNS;
}
- (instancetype)initWithDevice:(id<MTLDevice>)device error:(NSError **)error {
 if(!(self=[super init]))return nil;
 _zoom=1;_shaderStrength=0.5;_presented=0;_dropped=0;_gpuNS=0;_maxGPUNS=0;
 _device=device;_queue=[device newCommandQueue];_available=dispatch_semaphore_create(3);
 NSString *source=@"#include <metal_stdlib>\nusing namespace metal;\n"
 "struct S {float2 scale; uint effect; float strength;}; struct V { float4 position [[position]]; float2 uv; };\n"
 "vertex V nx_vertex(uint i [[vertex_id]],constant S& s [[buffer(0)]]) { const float2 p[6]={float2(-1,-1),float2(1,-1),float2(-1,1),float2(-1,1),float2(1,-1),float2(1,1)}; V v; v.position=float4(p[i]*s.scale,0,1); v.uv=float2((p[i].x+1)*0.5,(1-p[i].y)*0.5); return v; }\n"
 "fragment float4 nx_fragment(V v [[stage_in]],texture2d<ushort,access::read> image [[texture(0)]],constant S& s [[buffer(0)]]) { uint2 size=uint2(image.get_width(),image.get_height()); uint2 xy=min(uint2(clamp(v.uv,0.0f,1.0f)*float2(size)),size-1); ushort p=image.read(xy).r; float3 c=float3(float((p>>11)&31)/31.0f,float((p>>5)&63)/63.0f,float(p&31)/31.0f); if(s.effect>0){float scan=fract(v.uv.y*float(size.y))<0.5f ? 1.0f:1.0f-0.45f*s.strength;c*=scan;if(s.effect==2){uint channel=uint(v.position.x)%3;c*=float3(channel==0 ? 1.0f:1.0f-0.18f*s.strength,channel==1 ? 1.0f:1.0f-0.18f*s.strength,channel==2 ? 1.0f:1.0f-0.18f*s.strength);float2 uv=v.uv*2.0f-1.0f;c*=1.0f-0.08f*s.strength*dot(uv,uv);}}return float4(c,1); }\n";
 id<MTLLibrary> library=[device newLibraryWithSource:source options:nil error:error];if(!library)return nil;
 MTLRenderPipelineDescriptor *descriptor=[MTLRenderPipelineDescriptor new];descriptor.vertexFunction=[library newFunctionWithName:@"nx_vertex"];descriptor.fragmentFunction=[library newFunctionWithName:@"nx_fragment"];descriptor.colorAttachments[0].pixelFormat=MTLPixelFormatBGRA8Unorm;
 _pipeline=[device newRenderPipelineStateWithDescriptor:descriptor error:error];
 if(!_queue || !_pipeline)return nil;return self;
}
- (id<MTLCommandBuffer>)renderFrame:(NXVideoFrame *)frame toTexture:(id<MTLTexture>)target drawable:(id<CAMetalDrawable>)drawable {
 if(target.pixelFormat!=MTLPixelFormatBGRA8Unorm || !frame || !target.width || !target.height)return nil;
 // Drop presentation work under GPU pressure; never block the simulation/audio queue.
 if(dispatch_semaphore_wait(_available,DISPATCH_TIME_NOW)){++_dropped;return nil;}
 NSUInteger slot=_next++%3;
 id<MTLTexture> texture=_textures[slot];
 if(texture.width!=frame.width || texture.height!=frame.height){
  MTLTextureDescriptor *d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR16Uint width:frame.width height:frame.height mipmapped:NO];d.storageMode=MTLStorageModeShared;d.usage=MTLTextureUsageShaderRead;
  texture=[_device newTextureWithDescriptor:d];_textures[slot]=texture;
 }
 if(!texture){dispatch_semaphore_signal(_available);return nil;}
 [texture replaceRegion:MTLRegionMake2D(0,0,frame.width,frame.height) mipmapLevel:0 withBytes:frame.pixels.bytes bytesPerRow:frame.width*2];
 id<MTLCommandBuffer> command=[_queue commandBuffer];
 MTLRenderPassDescriptor *pass=[MTLRenderPassDescriptor renderPassDescriptor];pass.colorAttachments[0].texture=target;pass.colorAttachments[0].loadAction=MTLLoadActionClear;pass.colorAttachments[0].storeAction=MTLStoreActionStore;pass.colorAttachments[0].clearColor=MTLClearColorMake(0,0,0,1);
 id<MTLRenderCommandEncoder> encoder=[command renderCommandEncoderWithDescriptor:pass];
 if(!command || !encoder){dispatch_semaphore_signal(_available);return nil;}
 NXVideoLayout layout=NXVideoCalculateLayout(frame.width,frame.height,target.width,target.height,_scaleMode,_zoom,_displayAspect);
 NXVideoUniforms settings={{float(layout.width/target.width),float(layout.height/target.height)},uint32_t(_shader),float(fmax(0,fmin(1,_shaderStrength)))};
 [encoder setViewport:MTLViewport{0,0,double(target.width),double(target.height),0,1}];
 [encoder setRenderPipelineState:_pipeline];[encoder setVertexBytes:&settings length:sizeof(settings) atIndex:0];[encoder setFragmentBytes:&settings length:sizeof(settings) atIndex:0];[encoder setFragmentTexture:texture atIndex:0];[encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];[encoder endEncoding];
 if(drawable)[command presentDrawable:drawable];
 dispatch_semaphore_t available=_available;
 [command addCompletedHandler:^(id<MTLCommandBuffer> done){
  if(done.status==MTLCommandBufferStatusCompleted){++self->_presented;uint64_t ns=uint64_t(fmax(0,done.GPUEndTime-done.GPUStartTime)*1e9);self->_gpuNS.fetch_add(ns);uint64_t previous=self->_maxGPUNS.load();while(ns>previous && !self->_maxGPUNS.compare_exchange_weak(previous,ns)){} }
  dispatch_semaphore_signal(available);
 }];
 [command commit];return command;
}
- (NSDictionary *)statistics {uint64_t n=_presented.load();NSDictionary *values=@{@"presented":@(n),@"dropped":@(_dropped.load()),@"averageGPUms":@(n ? double(_gpuNS.load())/n/1e6:0),@"maxGPUms":@(double(_maxGPUNS.load())/1e6)};
 return values;
}
@end
@implementation NXMetalVideoView {
 NXMetalVideoRenderer *_renderer;
 uint64_t _sourceFrames,_uniqueFrames,_repeatFrames,_overwrittenFrames,_drawGaps,_noDrawable;
 double _nxFirstDrawTime,_nxLastDrawTime,_maxDrawGap,_maxDrawableWait;
 NXVideoFrame *_nxLastDrawnPicture;
}
- (instancetype)initWithFrame:(CGRect)frameRect {return [self initWithFrame:frameRect device:MTLCreateSystemDefaultDevice()];}
- (instancetype)initWithFrame:(CGRect)frameRect device:(id<MTLDevice>)device {
 if((self=[super initWithFrame:frameRect device:device])){
  _zoom=1;_shaderStrength=0.5;
  NSError *error=nil;if(device)_renderer=[[NXMetalVideoRenderer alloc]initWithDevice:device error:&error];
  _rendererFailure=error.localizedDescription ?: (_renderer ? nil:@"Metal is unavailable on this device.");
  self.colorPixelFormat=MTLPixelFormatBGRA8Unorm;self.framebufferOnly=YES;self.clearColor=MTLClearColorMake(0,0,0,1);self.paused=YES;self.enableSetNeedsDisplay=YES;self.delegate=self;
#if !TARGET_OS_OSX
  self.userInteractionEnabled=NO;
#endif
 }
 return self;
}
- (void)setVideoFrame:(NXVideoFrame *)frame {
 if(frame && frame!=_videoFrame){++_sourceFrames;if(_videoFrame && _videoFrame!=_nxLastDrawnPicture)++_overwrittenFrames;}
 _videoFrame=frame;
#if TARGET_OS_OSX
 self.needsDisplay=YES;
#else
 [self setNeedsDisplay];
#endif
}
- (void)drawInMTKView:(MTKView *)view {
 if(!_renderer || !_videoFrame)return;
 double now=CACurrentMediaTime();if(!_nxFirstDrawTime)_nxFirstDrawTime=now;
 if(_nxLastDrawTime){double gap=now-_nxLastDrawTime;_maxDrawGap=fmax(_maxDrawGap,gap);if(gap>0.025)++_drawGaps;}_nxLastDrawTime=now;
 double drawableStart=CACurrentMediaTime();id<CAMetalDrawable> drawable=view.currentDrawable;_maxDrawableWait=fmax(_maxDrawableWait,CACurrentMediaTime()-drawableStart);
 if(!drawable){++_noDrawable;return;}
 _renderer.scaleMode=_scaleMode;_renderer.shader=_shader;_renderer.zoom=_zoom;_renderer.displayAspect=_displayAspect;_renderer.shaderStrength=_shaderStrength;
 if([_renderer renderFrame:_videoFrame toTexture:drawable.texture drawable:drawable]){
  if(_videoFrame==_nxLastDrawnPicture)++_repeatFrames;else ++_uniqueFrames;
  _nxLastDrawnPicture=_videoFrame;
  [self didEncodeVideoFrame];
 }
}
- (void)mtkView:(MTKView *)view drawableSizeWillChange:(CGSize)size {}
- (NSDictionary *)videoStatistics{
 NSMutableDictionary *result=[(_renderer.statistics ?: @{}) mutableCopy];
 [result addEntriesFromDictionary:@{@"sourceFrames":@(_sourceFrames),@"uniqueFrames":@(_uniqueFrames),@"repeatFrames":@(_repeatFrames),@"overwrittenFrames":@(_overwrittenFrames),@"drawGapsOver25ms":@(_drawGaps),@"maxDrawGapMS":@(_maxDrawGap*1000),@"maxDrawableWaitMS":@(_maxDrawableWait*1000),@"noDrawable":@(_noDrawable),@"drawSeconds":@(_nxFirstDrawTime ? CACurrentMediaTime()-_nxFirstDrawTime:0),@"drawableWidth":@(self.drawableSize.width),@"drawableHeight":@(self.drawableSize.height)}];return result;
}
- (void)didEncodeVideoFrame {}
@end
