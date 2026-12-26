/* Copyright (c) 2026 Chris Silvertooth.
 * SPDX-License-Identifier: MPL-2.0
 */
#ifndef NX_GBA_SNAPSHOT_H
#define NX_GBA_SNAPSHOT_H
#include <mgba/internal/gb/audio.h>
#include <stdbool.h>
#include <string.h>

// Capture channel caches omitted by disk saves, without pointers or struct padding.
// Both platforms use the same field order at frame boundaries.
static size_t NXPSGSnapshot(struct GBAudio *a, unsigned char *p, bool load)
{
    size_t n = 0;
#define NX_FIELD(f) do { \
    if (p) { \
        if (load) memcpy(&a->f, p + n, sizeof(a->f)); \
        else memcpy(p + n, &a->f, sizeof(a->f)); \
    } \
    n += sizeof(a->f); \
} while (0)
    NX_FIELD(ch1.sweep.shift);
    NX_FIELD(ch1.sweep.time);
    NX_FIELD(ch1.sweep.step);
    NX_FIELD(ch1.sweep.direction);
    NX_FIELD(ch1.sweep.enable);
    NX_FIELD(ch1.sweep.occurred);
    NX_FIELD(ch1.sweep.realFrequency);
    NX_FIELD(ch1.envelope.length);
    NX_FIELD(ch1.envelope.duty);
    NX_FIELD(ch1.envelope.stepTime);
    NX_FIELD(ch1.envelope.initialVolume);
    NX_FIELD(ch1.envelope.currentVolume);
    NX_FIELD(ch1.envelope.direction);
    NX_FIELD(ch1.envelope.dead);
    NX_FIELD(ch1.envelope.nextStep);
    NX_FIELD(ch1.control.frequency);
    NX_FIELD(ch1.control.length);
    NX_FIELD(ch1.control.stop);
    NX_FIELD(ch1.lastUpdate);
    NX_FIELD(ch1.index);
    NX_FIELD(ch1.sample);
    NX_FIELD(ch2.sweep.shift);
    NX_FIELD(ch2.sweep.time);
    NX_FIELD(ch2.sweep.step);
    NX_FIELD(ch2.sweep.direction);
    NX_FIELD(ch2.sweep.enable);
    NX_FIELD(ch2.sweep.occurred);
    NX_FIELD(ch2.sweep.realFrequency);
    NX_FIELD(ch2.envelope.length);
    NX_FIELD(ch2.envelope.duty);
    NX_FIELD(ch2.envelope.stepTime);
    NX_FIELD(ch2.envelope.initialVolume);
    NX_FIELD(ch2.envelope.currentVolume);
    NX_FIELD(ch2.envelope.direction);
    NX_FIELD(ch2.envelope.dead);
    NX_FIELD(ch2.envelope.nextStep);
    NX_FIELD(ch2.control.frequency);
    NX_FIELD(ch2.control.length);
    NX_FIELD(ch2.control.stop);
    NX_FIELD(ch2.lastUpdate);
    NX_FIELD(ch2.index);
    NX_FIELD(ch2.sample);
    NX_FIELD(ch3.size);
    NX_FIELD(ch3.bank);
    NX_FIELD(ch3.enable);
    NX_FIELD(ch3.sample);
    NX_FIELD(ch3.length);
    NX_FIELD(ch3.volume);
    NX_FIELD(ch3.rate);
    NX_FIELD(ch3.stop);
    NX_FIELD(ch3.window);
    NX_FIELD(ch3.readable);
    NX_FIELD(ch3.wavedata32);
    NX_FIELD(ch3.nextUpdate);
    NX_FIELD(ch4.envelope.length);
    NX_FIELD(ch4.envelope.duty);
    NX_FIELD(ch4.envelope.stepTime);
    NX_FIELD(ch4.envelope.initialVolume);
    NX_FIELD(ch4.envelope.currentVolume);
    NX_FIELD(ch4.envelope.direction);
    NX_FIELD(ch4.envelope.dead);
    NX_FIELD(ch4.envelope.nextStep);
    NX_FIELD(ch4.ratio);
    NX_FIELD(ch4.frequency);
    NX_FIELD(ch4.power);
    NX_FIELD(ch4.stop);
    NX_FIELD(ch4.length);
    NX_FIELD(ch4.lfsr);
    NX_FIELD(ch4.nSamples);
    NX_FIELD(ch4.samples);
    NX_FIELD(ch4.lastEvent);
    NX_FIELD(ch4.sample);
    NX_FIELD(lastLeft);
    NX_FIELD(lastRight);
    NX_FIELD(capLeft);
    NX_FIELD(capRight);
    NX_FIELD(clock);
    NX_FIELD(volumeRight);
    NX_FIELD(volumeLeft);
    NX_FIELD(ch1Right);
    NX_FIELD(ch2Right);
    NX_FIELD(ch3Right);
    NX_FIELD(ch4Right);
    NX_FIELD(ch1Left);
    NX_FIELD(ch2Left);
    NX_FIELD(ch3Left);
    NX_FIELD(ch4Left);
    NX_FIELD(playingCh1);
    NX_FIELD(playingCh2);
    NX_FIELD(playingCh3);
    NX_FIELD(playingCh4);
    NX_FIELD(frame);
    NX_FIELD(skipFrame);
    NX_FIELD(enable);
#undef NX_FIELD
    return n;
}

#include "NXGBALink.h"
#include <mgba/core/blip_buf.h>
#include <mgba/core/serialize.h>
#include <mgba-util/vfs.h>

enum {
    NXGBHeader = 512,
    NXGBPairHeader = 16 + sizeof(struct NXGBALinkState),
    NXGBPairLimit = 2 * 1024 * 1024 - 64,
    NXGBSamples = 1024,
    NXGBRate = 32768
};

extern bool nxGBALinkUTC;

static struct NXGBALink *NXGBConnect(struct mCore *a, struct mCore *b)
{
    struct NXGBALink *link = NXLinkCreate(a, b);
    if (link) {
        nxGBALinkUTC = true;
        for (unsigned i = 0; i < 2; ++i) {
            link->cores[i]->rtc.override = RTC_FAKE_EPOCH;
            link->cores[i]->rtc.value = 946684800000LL;
        }
    }
    return link;
}

static void NXGBDisconnect(struct NXGBALink *link)
{
    if (!link) return;
    for (unsigned i = 0; i < 2; ++i) {
        link->cores[i]->rtc.override = RTC_NO_OVERRIDE;
        link->cores[i]->rtc.value = 0;
    }
    NXLinkDestroy(link);
    nxGBALinkUTC = false;
}

static uint32_t NXGBSave(struct mCore *core, uint8_t *p, size_t capacity)
{
    blip_t *left = core->getAudioChannel(core, 0), *right = core->getAudioChannel(core, 1);
    struct GBAAudio *audio = &((struct GBA *)core->board)->audio;
    uint32_t sizes[3] = {0, blip_snapshot_size(left), blip_snapshot_size(right)};
    size_t overhead = NXGBHeader + sizes[1] + sizes[2];
    if (capacity <= overhead || NXPSGSnapshot(&audio->psg, NULL, false) > NXGBHeader - 32) return 0;

    struct VFile *file = VFileMemChunk(NULL, 0);
    if (!file) return 0;
    bool ok = mCoreSaveStateNamed(core, file, SAVESTATE_SAVEDATA);
    ssize_t length = file->size(file);
    ok = ok && length > 0 && (size_t)length <= capacity - overhead &&
         file->seek(file, 0, SEEK_SET) == 0 && file->read(file, p + NXGBHeader, length) == length;
    file->close(file);
    if (!ok) return 0;

    sizes[0] = (uint32_t)length;
    memset(p, 0, NXGBHeader);
    memcpy(p, "NXGB0002", 8);
    memcpy(p + 8, sizes, sizeof(sizes));
    memcpy(p + 20, &audio->clock, 4);
    memcpy(p + 24, &audio->lastLeft, 2);
    memcpy(p + 26, &audio->lastRight, 2);
    NXPSGSnapshot(&audio->psg, p + 32, false);
    uint8_t *samples = p + NXGBHeader + length;
    if (!blip_snapshot_save(left, samples, sizes[1]) ||
        !blip_snapshot_save(right, samples + sizes[1], sizes[2])) return 0;
    return (uint32_t)(overhead + length);
}

static bool NXGBValid(const uint8_t *p, size_t size, struct mCore *core)
{
    if (size < NXGBHeader || memcmp(p, "NXGB0002", 8)) return false;
    uint32_t sizes[3];
    memcpy(sizes, p + 8, sizeof(sizes));
    if (!sizes[0] || !sizes[1] || !sizes[2] ||
        size != (size_t)NXGBHeader + sizes[0] + sizes[1] + sizes[2]) return false;
    return !core || (sizes[0] >= core->stateSize(core) &&
                     sizes[1] == blip_snapshot_size(core->getAudioChannel(core, 0)) &&
                     sizes[2] == blip_snapshot_size(core->getAudioChannel(core, 1)));
}

// Called only after validating the complete snapshot.
static bool NXGBLoad(struct mCore *core, const uint8_t *p)
{
    uint32_t sizes[3];
    memcpy(sizes, p + 8, sizeof(sizes));
    struct VFile *file = VFileFromConstMemory(p + NXGBHeader, sizes[0]);
    if (!file) return false;
    bool ok = mCoreLoadStateNamed(core, file, SAVESTATE_SAVEDATA);
    file->close(file);
    if (!ok) return false;
    struct GBAAudio *audio = &((struct GBA *)core->board)->audio;
    memcpy(&audio->clock, p + 20, 4);
    memcpy(&audio->lastLeft, p + 24, 2);
    memcpy(&audio->lastRight, p + 26, 2);
    NXPSGSnapshot(&audio->psg, (uint8_t *)p + 32, true);
    const uint8_t *samples = p + NXGBHeader + sizes[0];
    return blip_snapshot_load(core->getAudioChannel(core, 0), samples, sizes[1]) &&
           blip_snapshot_load(core->getAudioChannel(core, 1), samples + sizes[1], sizes[2]);
}

static uint32_t NXGBSavePair(struct NXGBALink *link, uint8_t *out)
{
    uint32_t lengths[2], offset = NXGBPairHeader;
    for (unsigned i = 0; i < 2; ++i) {
        lengths[i] = NXGBSave(link->cores[i], out + offset, NXGBPairLimit - offset);
        if (!lengths[i]) return 0;
        offset += lengths[i];
    }
    struct NXGBALinkState cable = NXLinkSave(link);
    memcpy(out, "NXGBPAIR", 8);
    memcpy(out + 8, lengths, sizeof(lengths));
    memcpy(out + 16, &cable, sizeof(cable));
    return offset;
}

static uint32_t NXGBPairSize(const uint8_t *p, size_t size, struct NXGBALink *link)
{
    if (!p || size < NXGBPairHeader || memcmp(p, "NXGBPAIR", 8)) return 0;
    uint32_t lengths[2], version;
    memcpy(lengths, p + 8, sizeof(lengths));
    memcpy(&version, p + 16, sizeof(version));
    size_t total = (size_t)NXGBPairHeader + lengths[0] + lengths[1];
    if (version != 2 || total > size || total > NXGBPairLimit) return 0;
    p += NXGBPairHeader;
    for (unsigned i = 0; i < 2; ++i) {
        if (!NXGBValid(p, lengths[i], link ? link->cores[i] : NULL)) return 0;
        p += lengths[i];
    }
    return (uint32_t)total;
}

static bool NXGBApplyPair(struct NXGBALink *link, const uint8_t *p)
{
    uint32_t first;
    struct NXGBALinkState cable;
    memcpy(&first, p + 8, sizeof(first));
    memcpy(&cable, p + 16, sizeof(cable));
    NXLinkPrepareLoad(link);
    return NXGBLoad(link->cores[0], p + NXGBPairHeader) &&
           NXGBLoad(link->cores[1], p + NXGBPairHeader + first) &&
           NXLinkLoad(link, &cable);
}

static bool NXGBRestorePair(struct NXGBALink *link, const uint8_t *p, size_t size)
{
    if (!link || !size || NXGBPairSize(p, size, link) != size) return false;
    // Native loaders can fail after changing a board. Keep the cable and both
    // machines at the previous boundary if either payload is rejected.
    uint8_t *backup = malloc(NXGBPairLimit);
    if (!backup) return false;
    bool ok = false;
    if (NXGBSavePair(link, backup)) {
        ok = NXGBApplyPair(link, p);
        if (!ok) NXGBApplyPair(link, backup);
    }
    free(backup);
    return ok;
}
#endif
