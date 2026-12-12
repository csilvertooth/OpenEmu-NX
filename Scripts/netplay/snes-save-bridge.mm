// Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
// Bounded, isolated real-core continuation probe; never opens library or user saves.
#import <Cocoa/Cocoa.h>
#import <OpenEmuBase/OEGameCore.h>
#import <OpenEmuBase/OEGameCoreController.h>
#import <OpenEmuBase/OERingBuffer.h>
#import <CommonCrypto/CommonDigest.h>
@interface OEGameCore (NXCheckpoint)
- (NSData *)portableCheckpointWithError:(NSError **)error;
@end
@interface NXSaveProbeOwner:OEGameCoreController
@property NSURL *root;
@end
@implementation NXSaveProbeOwner
- (NSURL *)supportDirectory{return [self.root URLByAppendingPathComponent:@"Support"];}
- (NSURL *)biosDirectory{return [self.root URLByAppendingPathComponent:@"BIOS"];}
@end
int main(int argc,char **argv){@autoreleasepool{
 if(argc!=6)return 2;
 NSBundle *bundle=[NSBundle bundleWithPath:@(argv[1])];NSError *error=nil;
 if(![bundle loadAndReturnError:&error]){fprintf(stderr,"%s\n",error.description.UTF8String);return 3;}
 NXSaveProbeOwner *owner=[[NXSaveProbeOwner alloc]initWithBundle:bundle];owner.root=[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
 for(NSURL *url in @[owner.supportDirectory,owner.biosDirectory])[[NSFileManager defaultManager]createDirectoryAtURL:url withIntermediateDirectories:YES attributes:nil error:&error];
 OEGameCore *core=[owner newGameCore];core.owner=owner;core.systemIdentifier=@"openemu.system.snes";
 if(![core loadFileAtPath:@(argv[2]) error:&error])return 4;
 dispatch_semaphore_t ready=dispatch_semaphore_create(0);
 [core setupEmulationWithCompletionHandler:^{dispatch_semaphore_signal(ready);}];
 NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:20];
 while(dispatch_semaphore_wait(ready,DISPATCH_TIME_NOW)){if(deadline.timeIntervalSinceNow<0)return 5;[[NSRunLoop currentRunLoop]runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:.01]];}
 if(strcmp(argv[3],"-")!=0){NSData *state=[NSData dataWithContentsOfFile:@(argv[3])];if(![core deserializeState:state withError:&error]){fprintf(stderr,"restore: %s\n",error.description.UTF8String);return 6;}}
 int frames=atoi(argv[5]);if(frames<1 || frames>3600)return 7;
 unsigned long audioBytes=0;
 for(int i=0;i<frames;i++){
  [core getVideoBufferWithHint:NULL];[core executeFrame];
  for(NSUInteger j=0;j<core.audioBufferCount;j++){OERingBuffer *ring=(OERingBuffer *)[core audioBufferAtIndex:j];ring.anticipatesUnderflow=NO;char buf[65536];NSUInteger n;while((n=[ring read:buf maxLength:MIN(sizeof(buf),ring.availableBytes)]))audioBytes+=n;}
 }
 NSData *checkpoint=[core portableCheckpointWithError:&error];
 if(!checkpoint.length || ![checkpoint writeToFile:@(argv[4]) options:NSDataWritingAtomic error:&error])return 8;
 printf("{\"frames\":%d,\"audio_bytes\":%lu,\"state_bytes\":%lu}\n",frames,audioBytes,(unsigned long)checkpoint.length);
 [core stopEmulation];return audioBytes>0?0:9;
}}
