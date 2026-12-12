// Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
#include "emu_runtime.h"
#include "compatibility_generated.h"
#include "snes9x.h"
#include "memmap.h"
#include "gfx.h"
#include "ppu.h"
#include "apu/apu.h"
#include "controls.h"
#include "snapshot.h"
#include "display.h"
#include "conffile.h"
#include "sha256.h"
#include "getset.h"
#include <vector>
#include <string>
#include <memory>
#include <cstring>
#include <cstdio>
#include <cstdlib>

struct emu_runtime {
    std::vector<uint16_t> video;
    std::vector<int16_t> audio;
    uint32_t state_size = 0, players = 2;
    bool memory = false, apu = false, graphics = false, failed = false;
};
static emu_runtime *active = nullptr;
static bool renderCurrentFrame = true;
// Keep one initialized core available for another session of the same ROM.
// Snes9x owns process globals. Reload ROMs through the initialized core,
// as the native frontend does, rather than initializing global subsystems twice.
static bool used = false;
static emu_runtime *idle = nullptr;
static std::vector<uint8_t> initialState;
static std::string loadedROM;
static std::string romIdentity(const uint8_t *rom, uint32_t length) {
    uint8_t digest[32]; sha256sum(const_cast<uint8_t *>(rom), length, digest);
    return std::string(reinterpret_cast<const char *>(digest), sizeof(digest));
}
static bool valid(emu_runtime *r) { return r && r == active && !r->failed; }
static void samples(void *context) {
    auto *r = static_cast<emu_runtime *>(context);
    int count = S9xGetSampleCount();
    if (count <= 0) return;
    size_t start = r->audio.size();
    r->audio.resize(start + count);
    if (!S9xMixSamples(reinterpret_cast<uint8 *>(r->audio.data() + start), count))
        r->failed = true;
}
static void cleanup(emu_runtime *r) {
    S9xSetSamplesAvailableCallback(nullptr, nullptr);
    S9xUnmapAllControls();
    if (r->graphics) S9xGraphicsDeinit();
    if (r->apu) S9xDeinitAPU();
    if (r->memory) Memory.Deinit();
}
const char *emu_compatibility_id(void) { return NX_SNES_COMPATIBILITY_ID; }
uint32_t emu_runtime_abi(void) { return EMU_RUNTIME_ABI; }
static unsigned configuredPlayers() {
    const char *value = getenv("NX_NETPLAY_PLAYERS");
    if (!value) return 2;
    return value[0]>='2' && value[0]<='5' && !value[1] ? unsigned(value[0]-'0') : 0;
}
const char *emu_runtime_profile(void) {
    static const char *profiles[]={"invalid", "invalid", "snes9x-1.63-general-v2-abi1",
        "snes9x-1.63-mp3-v1-abi1", "snes9x-1.63-mp4-v1-abi1", "snes9x-1.63-mp5-v1-abi1"};
    return profiles[active ? active->players : configuredPlayers()];
}
int32_t emu_create(uint32_t abi, const uint8_t *rom, uint32_t length, emu_runtime **out) {
    if (!out) return EMU_ARGUMENT;
    *out = nullptr;
    if (abi != EMU_RUNTIME_ABI) return EMU_ABI;
    if (!configuredPlayers()) return EMU_ARGUMENT;
    if (!rom || !length) return EMU_ARGUMENT;
    if (length > 8u*1024u*1024u) return EMU_ROM;
    if (active) return EMU_BUSY;
    if (idle && idle->players == configuredPlayers() && loadedROM == romIdentity(rom, length)) {
        active = idle; idle = nullptr;
        if (emu_state_restore(active, initialState.data(), uint32_t(initialState.size())) != EMU_OK) {
            active->failed = true; cleanup(active); delete active; active = nullptr; return EMU_STATE;
        }
        *out = active; return EMU_OK;
    }
    if (idle) {
        // Local play/identity discovery may have used another game. LoadROMMem
        // performs the core's normal cartridge reset while allocations remain
        // owned by this single idle core. No save bytes are imported here.
        active = idle; idle = nullptr;
        // Rewind the previous cartridge to its captured factory state first.
        // Snes9x's cartridge reset intentionally preserves a few PPU/APU fields;
        // allowing prior gameplay there would change the new initial hash.
        if (emu_state_restore(active,initialState.data(),uint32_t(initialState.size()))!=EMU_OK) {
            active->failed=true; cleanup(active); delete active; active=nullptr;
            return EMU_STATE;
        }
        active->players = configuredPlayers(); active->audio.clear();
        if (!Memory.LoadROMMem(rom, length)) {
            active->failed=true; cleanup(active); delete active; active=nullptr;
            return EMU_ROM;
        }
        S9xSetController(0, CTL_JOYPAD, 0, 0, 0, 0);
        if (active->players>2) S9xSetController(1, CTL_MP5, 1, 2, active->players>=4?3:-1, active->players>=5?4:-1);
        else S9xSetController(1, CTL_JOYPAD, 1, 0, 0, 0);
        if (active->players>2) S9xControlsSoftReset();
        GFX.Screen=active->video.data();
        active->state_size=16+S9xFreezeSize();
        loadedROM=romIdentity(rom,length); initialState.resize(active->state_size);
        if (emu_state_copy(active,initialState.data(),uint32_t(initialState.size()))!=EMU_OK) {
            active->failed=true; cleanup(active); delete active; active=nullptr;
            return EMU_INTERNAL;
        }
        *out=active; return EMU_OK;
    }
    if (used) return EMU_RESTART_REQUIRED;
    if (length > 8u*1024u*1024u) return EMU_ROM;
    std::unique_ptr<emu_runtime> r;
    try {
        r.reset(new emu_runtime);
        r->players = configuredPlayers();
        r->video.resize(MAX_SNES_WIDTH * MAX_SNES_HEIGHT);
        r->audio.reserve(8192);
        used = true;
        memset(&Settings, 0, sizeof(Settings));
        Settings.MouseMaster = Settings.SuperScopeMaster = true;
        Settings.MultiPlayer5Master = Settings.JustifierMaster = true;
        Settings.SoundPlaybackRate = Settings.SoundInputRate = 32040;
        Settings.DynamicRateLimit = 5;
        Settings.Transparency = true;
        Settings.DontSaveOopsSnapshot = Settings.NoPatch = true;
        Settings.InterpolationMethod = DSP_INTERPOLATION_GAUSSIAN;
        Settings.OneClockCycle = ONE_CYCLE;
        Settings.OneSlowClockCycle = SLOW_ONE_CYCLE;
        Settings.TwoClockCycles = TWO_CYCLES;
        Settings.SuperFXClockMultiplier = 100;
        Settings.BlockInvalidVRAMAccessMaster = true;
        Settings.HDMATimingHack = 100;
        Settings.MaxSpriteTilesPerLine = 34;
        GFX.InfoString.clear(); GFX.InfoStringTimeout = 0;
        S9xUnmapAllControls();
        const char *keys[] = {"Up","Down","Left","Right","A","B","X","Y","L","R","Start","Select"};
        for (int p=1; p<=5; ++p) for (int b=0; b<12; ++b) {
            char command[32]; snprintf(command, sizeof(command), "Joypad%d %s", p, keys[b]);
            S9xMapButton((p<<16)|b, S9xGetCommandT(command), false);
        }
        r->memory = Memory.Init();
        if (r->memory) r->apu = S9xInitAPU();
        if (r->apu) r->graphics = S9xGraphicsInit();
        if (!r->graphics || !S9xInitSound(100)) { cleanup(r.get()); return EMU_INTERNAL; }
        S9xSetSamplesAvailableCallback(samples, r.get());
        if (!Memory.LoadROMMem(rom, length)) { cleanup(r.get()); return EMU_ROM; }
        S9xSetController(0, CTL_JOYPAD, 0, 0, 0, 0);
        if (r->players>2) S9xSetController(1, CTL_MP5, 1, 2, r->players>=4?3:-1, r->players>=5?4:-1);
        else S9xSetController(1, CTL_JOYPAD, 1, 0, 0, 0);
        // Commit multitap topology before the initial rollback snapshot. The core
        // otherwise defers it until a latch edge, but restore resets it immediately.
        if (r->players>2) S9xControlsSoftReset();
        GFX.Screen = r->video.data();
        r->state_size = 16 + S9xFreezeSize();
        active = r.release();
        loadedROM = romIdentity(rom, length);
        initialState.resize(active->state_size);
        if (emu_state_copy(active, initialState.data(), uint32_t(initialState.size())) != EMU_OK) {
            cleanup(active); delete active; active = nullptr; return EMU_INTERNAL;
        }
        *out = active;
        return EMU_OK;
    } catch (...) { if (r) cleanup(r.get()); return EMU_INTERNAL; }
}
uint32_t emu_frame_duration_us(emu_runtime *r) { return valid(r) && Settings.PAL ? 19997u : 16639u; }
void emu_destroy(emu_runtime *r) {
    if (!r || r != active) return;
    if (r->failed) { cleanup(r); active = nullptr; delete r; return; }
    idle = r; active = nullptr;
}
int32_t emu_step(emu_runtime *r, uint16_t p1, uint16_t p2, emu_frame *out) {
    const uint16_t pads[]={p1,p2};
    return emu_step_players(r,pads,2,out);
}
static int32_t stepFrame(emu_runtime *r, const uint16_t *pads, uint32_t count, emu_frame *out, bool render) {
    if (!valid(r) || !out || !pads || count!=r->players) return EMU_ARGUMENT;
    for (unsigned p=0;p<count;++p) if (pads[p]&0xf000) return EMU_ARGUMENT;
    *out = {};
    try {
        // Reapply every button, including releases, so restoring needs no hidden
        // host-side previous-input cache. Plain joypads have no command repeats.
        for (unsigned p=0;p<5;++p) for (unsigned b=0;b<12;++b)
            S9xReportButton(((p+1)<<16)|b, p<count ? (pads[p]>>b)&1 : false);
        r->audio.clear(); GFX.Screen = r->video.data();
        renderCurrentFrame = render; IPPU.RenderThisFrame = render;
        S9xMainLoop();
        // APU callbacks normally drain in scanline-sized batches. Return the
        // remainder at this frame boundary too: otherwise a checkpoint omits
        // queued output, and restoring shifts every subsequent audio block.
        // This port uses identical input/output rates (no host resampling).
        S9xLandSamples();
        if (r->failed) return EMU_INTERNAL;
        out->video = r->video.data(); out->width = IPPU.RenderedScreenWidth;
        out->height = IPPU.RenderedScreenHeight; out->pitch = GFX.RealPPL;
        out->audio = r->audio.data(); out->audio_frames = uint32_t(r->audio.size()/2);
        return EMU_OK;
    } catch (...) { r->failed = true; return EMU_INTERNAL; }
}
int32_t emu_step_players(emu_runtime *r, const uint16_t *pads, uint32_t count, emu_frame *out) {
    return stepFrame(r,pads,count,out,true);
}
int32_t emu_step_players_replay(emu_runtime *r, const uint16_t *pads, uint32_t count, emu_frame *out) {
    return stepFrame(r,pads,count,out,false);
}
int32_t emu_state_size(emu_runtime *r, uint32_t *size) {
    if (!valid(r) || !size) return EMU_ARGUMENT;
    *size = r->state_size; return EMU_OK;
}
int32_t emu_state_copy(emu_runtime *r, uint8_t *out, uint32_t capacity) {
    if (!valid(r) || !out) return EMU_ARGUMENT;
    if (capacity < r->state_size) return EMU_BUFFER;
    try {
        memset(out, 0, r->state_size);
        memcpy(out, "EMUSNES1", 8);
        uint32_t raw_size = r->state_size - 16;
        for (int i=0; i<4; ++i) out[8+i] = uint8_t(raw_size >> (8*i));
        out[12] = OpenBus; out[13] = r->players>2 ? r->players : 0;
        // Captures occur only at frame boundaries. This renderer-cache flag is
        // reset at the next screen refresh and is not emulated machine state.
        // Canonicalize its serialized value without changing the live cache.
        struct CacheFlag {
            bool8 previous=PPU.RecomputeClipWindows;
            CacheFlag(){PPU.RecomputeClipWindows=false;}
            ~CacheFlag(){PPU.RecomputeClipWindows=previous;}
        } cacheFlag;
        return S9xFreezeGameMem(out+16, raw_size) ? EMU_OK : EMU_INTERNAL;
    } catch (...) { r->failed = true; return EMU_INTERNAL; }
}
int32_t emu_state_restore(emu_runtime *r, const uint8_t *data, uint32_t size) {
    if (!valid(r) || !data) return EMU_ARGUMENT;
    if (size != r->state_size || memcmp(data, "EMUSNES1", 8) || data[13] != (r->players>2 ? r->players : 0) || data[14] || data[15])
        return EMU_STATE;
    uint32_t raw_size = 0;
    for (int i=0; i<4; ++i) raw_size |= uint32_t(data[8+i]) << (8*i);
    if (raw_size != size-16) return EMU_STATE;
    try {
        // These snapshots are complete, same-version in-memory states. Use the
        // core's fast restore path: resetting the entire console first needlessly
        // rebuilds APU/ROM state on every rollback. Restore the setting even on
        // an invalid snapshot; persistent/local save format stays unchanged.
        struct RestoreMode {
            bool8 previous = Settings.FastSavestates;
            RestoreMode() { Settings.FastSavestates = true; }
            ~RestoreMode() { Settings.FastSavestates = previous; }
        } mode;
        if (S9xUnfreezeGameMem(data+16, raw_size) != SUCCESS) return EMU_STATE;
        // Snes9x's snapshot omits this execution-relevant global.
        OpenBus = data[12];
        r->audio.clear(); S9xClearSamples();
        std::fill(r->video.begin(), r->video.end(), 0);
        GFX.Screen = r->video.data();
        return EMU_OK;
    } catch (...) { r->failed = true; return EMU_INTERNAL; }
}

// Port callbacks: no UI, filesystem saves, host clock pacing or input polling.
bool8 S9xOpenSnapshotFile(const char *, bool8, STREAM *) { return false; }
void S9xCloseSnapshotFile(STREAM) {}
void S9xMessage(int, int, const char *message) { fprintf(stderr, "[Snes9x] %s\n", message); }
// /dev/null is a file, so child paths cannot resolve to accidental sidecars.
std::string S9xGetDirectory(enum s9x_getdirtype) { return "/dev/null"; }
std::string S9xGetFilenameInc(std::string, enum s9x_getdirtype) { return ""; }
void S9xAutoSaveSRAM(void) {}
void S9xSyncSpeed(void) { IPPU.RenderThisFrame = renderCurrentFrame; }
bool8 S9xOpenSoundDevice(void) { return true; }
bool8 S9xInitUpdate(void) { return true; }
bool8 S9xDeinitUpdate(int, int) { return true; }
bool8 S9xContinueUpdate(int, int) { return true; }
const char *S9xStringInput(const char *) { return nullptr; }
bool S9xPollButton(uint32, bool *pressed) { if (pressed) *pressed=false; return false; }
bool S9xPollPointer(uint32, int16 *x, int16 *y) { if(x)*x=0; if(y)*y=0; return false; }
bool S9xPollAxis(uint32, int16 *value) { if(value)*value=0; return false; }
bool8 S9xDoScreenshot(int, int) { return false; }
void S9xToggleSoundChannel(int) {}
void SetInfoDlgColor(unsigned char, unsigned char, unsigned char) {}
void S9xExit(void) { if(active) active->failed=true; }
void S9xHandlePortCommand(s9xcommand_t, int16, int16) {}
void S9xExtraUsage(void) {}
void S9xParseArg(char **, int &, int) {}
void S9xParsePortConfig(ConfigFile &, int) {}
