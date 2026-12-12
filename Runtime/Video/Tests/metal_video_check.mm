// Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
#include "../NXMetalVideo.inc"
#include <cassert>
#include <cstdio>
#include <vector>
int main(){@autoreleasepool{
 id<MTLDevice> device=MTLCreateSystemDefaultDevice();if(!device){fprintf(stderr,"Metal device unavailable\n");return 2;}
 NSError *error=nil;NXMetalVideoRenderer *renderer=[[NXMetalVideoRenderer alloc]initWithDevice:device error:&error];if(!renderer){fprintf(stderr,"Metal pipeline: %s\n",error.localizedDescription.UTF8String);return 1;}
 uint16_t source[]={0xf800,0x07e0,0x1111,0x001f,0xffff,0x2222};
 NXVideoFrame *frame=[NXVideoFrame frameWithPixels:source width:2 height:2 pitch:3];assert(frame.pixels.length==8);source[0]=0; // owned copy, padding is not displayed
 assert(![NXVideoFrame frameWithPixels:source width:3 height:2 pitch:2]);
 assert(![NXVideoFrame frameWithPixels:source width:8192 height:2 pitch:8192]);
 MTLTextureDescriptor *d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:8 height:4 mipmapped:NO];d.storageMode=MTLStorageModeShared;d.usage=MTLTextureUsageRenderTarget;
 id<MTLTexture> target=[device newTextureWithDescriptor:d];auto run=[&](NXVideoFrame*f){id<MTLCommandBuffer>command=[renderer renderFrame:f toTexture:target drawable:nil];assert(command);[command waitUntilCompleted];assert(command.status==MTLCommandBufferStatusCompleted);};run(frame);
 uint8_t out[8*4*4];[target getBytes:out bytesPerRow:32 fromRegion:MTLRegionMake2D(0,0,8,4) mipmapLevel:0];
 auto pixel=[&](int x,int y,int r,int g,int b){auto*p=out+(y*8+x)*4;assert(p[0]==b&&p[1]==g&&p[2]==r&&p[3]==255);};
 pixel(0,0,0,0,0);pixel(7,3,0,0,0); // centered pillarbox
 pixel(2,0,255,0,0);pixel(5,0,0,255,0);pixel(2,3,0,0,255);pixel(5,3,255,255,255);
 // Resize and reuse all three in-flight texture slots repeatedly.
 for(int i=0;i<20;i++){std::vector<uint16_t>p((i%2?5:7)*3,uint16_t(i%2?0xf800:0x001f));run([NXVideoFrame frameWithPixels:p.data() width:i%2?5:7 height:3 pitch:i%2?5:7]);}
 // Geometry remains aspect-correct unless the user explicitly selects stretching.
 NXVideoLayout fit=NXVideoCalculateLayout(256,224,1920,1080,NXVideoScaleFit,1,4.0/3);
 assert(fabs(fit.width-1440)<0.01 && fabs(fit.height-1080)<0.01);
 NXVideoLayout fill=NXVideoCalculateLayout(256,224,1920,1080,NXVideoScaleFill,1,4.0/3);
 assert(fabs(fill.width-1920)<0.01 && fabs(fill.height-1440)<0.01);
 NXVideoLayout integer=NXVideoCalculateLayout(256,224,1920,1080,NXVideoScaleInteger,1,4.0/3);
 assert(integer.width==1024 && integer.height==896);
 NXVideoLayout iz=NXVideoCalculateLayout(256,224,1920,1080,NXVideoScaleInteger,1.25,4.0/3);assert(iz.width==1280 && iz.height==1120);
 NXVideoLayout stretch=NXVideoCalculateLayout(256,224,1920,1080,NXVideoScaleStretch,1,0);
 assert(stretch.width==1920 && stretch.height==1080);
 NXVideoLayout zoom=NXVideoCalculateLayout(256,224,1920,1080,NXVideoScaleFit,1.25,4.0/3);assert(fabs(zoom.width-1800)<0.01 && fabs(zoom.height-1350)<0.01);
 // A white frame makes scanline and CRT modulation directly observable in GPU readback.
 uint16_t white[]={0xffff,0xffff,0xffff,0xffff};NXVideoFrame *plain=[NXVideoFrame frameWithPixels:white width:2 height:2 pitch:2];
 renderer.scaleMode=NXVideoScaleStretch;renderer.shader=NXVideoShaderSharp;run(plain);[target getBytes:out bytesPerRow:32 fromRegion:MTLRegionMake2D(0,0,8,4) mipmapLevel:0];pixel(0,0,255,255,255);
 renderer.shader=NXVideoShaderScanlines;renderer.shaderStrength=1;run(plain);[target getBytes:out bytesPerRow:32 fromRegion:MTLRegionMake2D(0,0,8,4) mipmapLevel:0];assert(out[0]==255 && out[32]<200);
 renderer.shader=NXVideoShaderCRT;run(plain);[target getBytes:out bytesPerRow:32 fromRegion:MTLRegionMake2D(0,0,8,4) mipmapLevel:0];assert(out[2]>out[0]);
 renderer.shaderStrength=0;run(plain);[target getBytes:out bytesPerRow:32 fromRegion:MTLRegionMake2D(0,0,8,4) mipmapLevel:0];pixel(0,0,255,255,255);
 // Fill really crops top/bottom; it must not silently stretch the source.
 uint16_t bands[16]={0xf800,0xf800,0xf800,0xf800,0xffff,0xffff,0xffff,0xffff,0xffff,0xffff,0xffff,0xffff,0x001f,0x001f,0x001f,0x001f};
 NXVideoFrame *striped=[NXVideoFrame frameWithPixels:bands width:4 height:4 pitch:4];renderer.shader=NXVideoShaderSharp;renderer.scaleMode=NXVideoScaleFill;run(striped);[target getBytes:out bytesPerRow:32 fromRegion:MTLRegionMake2D(0,0,8,4) mipmapLevel:0];pixel(0,0,255,255,255);pixel(7,3,255,255,255);
 renderer.scaleMode=NXVideoScaleStretch;run(striped);[target getBytes:out bytesPerRow:32 fromRegion:MTLRegionMake2D(0,0,8,4) mipmapLevel:0];pixel(0,0,255,0,0);pixel(7,3,0,0,255);
 printf("Metal stats: %s\n",renderer.statistics.description.UTF8String);
 puts("PASS Metal geometry fit/integer/fill/stretch/zoom, scanline/CRT effects, zero-strength identity; Metal shader compilation, RGB565 colors/orientation, nearest sampling, owned padded frames, letterboxing, resize and texture reuse");
}}
