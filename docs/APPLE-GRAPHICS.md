# Apple graphics: Metal migration


## Current paths

| Path | Emulation / drawing | Frame display | Status |
| --- | --- | --- | --- |
| Mac local bitmap cores (NES, SNES, GB/GBA, Genesis and similar) | CPU core produces bitmap | OpenEmuKit MTLGameRenderer | Existing Metal presentation |
| Mac network players and spectators | Shared portable runtime / received RGB565 frames | NXMetalVideoView | Shared Metal presentation in library test.15 |
| Mac Nintendo 64 (Mupen64Plus/GLideN64) | GLideN64 OpenGL 3 | OpenEmuKit GL-to-Metal bridge | Legacy core renderer must be replaced |
| Mac Dreamcast (Flycast) | OpenGL 3 integration | OpenEmuKit GL-to-Metal bridge | Legacy core renderer must be replaced |
| Mac PSP (PPSSPP) | OpenGL 3 integration | OpenEmuKit GL-to-Metal bridge | Legacy core renderer must be replaced |

The 2D cores normally emulate the console on the CPU. Metal displays their completed frames; this does not mean that CPU, sound and console simulation should move to GPU shaders.

Source evidence: OpenEmuKit/Source/MTLGameRenderer.swift, MTL3DGameRenderer.swift and OpenGLGameRenderer.swift; Mupen64Plus/MupenGameCore.m; Dolphin/DolphinGameCore.mm; Flycast/OpenEmu/FlycastGameCore.mm; PPSSPP/PPSSPP-Core/PPSSPPGameCore.mm. This is an inventory of the current integrations, not a claim about every upstream backend's capabilities.

## Shared frame renderer

Runtime/Video/NXMetalVideo.h and NXMetalVideo.inc define an owned RGB565 frame, a reusable Metal renderer and an MTKView. Mac network players and spectators use this implementation. Runtime shader compilation creates a vertex/fragment pipeline for RGB565 conversion, nearest sampling and centered aspect-preserving display. Each submitted frame owns its pixel bytes before the emulator can reuse its buffer; pitched inputs are packed row by row.

Three independent upload textures and an in-flight bound prevent CPU uploads from modifying a texture still being read by the GPU. If the GPU is full, presentation work is dropped without blocking the emulation/audio queue. Existing network audio-clock frame selection, input sampling, rollback, save paths and the continuous local audio FIFO are unchanged. Diagnostic screenshot export may still use a bitmap encoder; normal playback no longer creates UIImage/NSImage/CGImage objects for each game frame.
