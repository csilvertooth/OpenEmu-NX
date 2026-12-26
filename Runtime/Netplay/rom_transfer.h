// Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
#pragma once

#include "multiplayer_save.h"
#include <algorithm>
#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <memory>
#include <stdexcept>
#include <string>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <unistd.h>
#include <utility>
#ifndef __APPLE__
#include <openssl/evp.h>
#endif

namespace emu {
namespace rom_detail {
inline void validate(const std::string &path, uint64_t limit) {
    if (path.empty() || path.find('\0') != std::string::npos || !limit || limit > UINT32_MAX)
        throw std::runtime_error("Invalid ROM path or size limit");
}

class SHA256Stream {
#ifdef __APPLE__
    CC_SHA256_CTX context_{};
#else
    std::unique_ptr<EVP_MD_CTX, decltype(&EVP_MD_CTX_free)> context_{EVP_MD_CTX_new(),
                                                                     EVP_MD_CTX_free};
#endif
  public:
    SHA256Stream() {
#ifdef __APPLE__
        if (!CC_SHA256_Init(&context_))
#else
        if (!context_ || !EVP_DigestInit_ex(context_.get(), EVP_sha256(), nullptr))
#endif
            throw std::runtime_error("Cannot initialize ROM SHA-256");
    }

    bool update(const Bytes &chunk) {
#ifdef __APPLE__
        return CC_SHA256_Update(&context_, chunk.data(), static_cast<CC_LONG>(chunk.size()));
#else
        return EVP_DigestUpdate(context_.get(), chunk.data(), chunk.size());
#endif
    }

    bool finish(SaveDigest &digest) {
#ifdef __APPLE__
        return CC_SHA256_Final(digest.data(), &context_);
#else
        return EVP_DigestFinal_ex(context_.get(), digest.data(), nullptr);
#endif
    }
};
} // namespace rom_detail

class ROMSource {
    std::unique_ptr<FILE, decltype(&fclose)> file_{nullptr, fclose};
    uint64_t size_ = 0;
    SaveDigest digest_{};

  public:
    ROMSource(const std::string &path, uint64_t limit) {
        rom_detail::validate(path, limit);
        file_.reset(fopen(path.c_str(), "rb"));
        struct stat info{};
        if (!file_ || fstat(fileno(file_.get()), &info) || !S_ISREG(info.st_mode) ||
            info.st_size <= 0 || static_cast<uint64_t>(info.st_size) > limit)
            throw std::runtime_error("Cannot open ROM or invalid ROM size");
        size_ = static_cast<uint64_t>(info.st_size);

        rom_detail::SHA256Stream hash;
        for (uint64_t offset = 0; offset < size_; offset += SaveTransfer::chunkSize())
            if (!hash.update(chunk(offset)))
                throw std::runtime_error("Cannot hash ROM");
        if (!hash.finish(digest_))
            throw std::runtime_error("Cannot finish ROM SHA-256");
    }

    uint64_t size() const { return size_; }
    SaveDigest digest() const { return digest_; }

    // Each peer has its own ordered request cursor. Keep reads independent.
    Bytes chunk(uint64_t offset) const {
        if (offset >= size_ || offset % SaveTransfer::chunkSize())
            throw std::runtime_error("Invalid ROM chunk request");
        Bytes data(std::min<uint64_t>(SaveTransfer::chunkSize(), size_ - offset));
        size_t used = 0;
        while (used < data.size()) {
            ssize_t count = pread(fileno(file_.get()), data.data() + used, data.size() - used,
                                  static_cast<off_t>(offset + used));
            if (count < 0 && errno == EINTR)
                continue;
            if (count <= 0)
                throw std::runtime_error("Cannot read complete ROM chunk");
            used += static_cast<size_t>(count);
        }
        return data;
    }
};

class ROMTransfer {
    std::string destination_, temporary_;
    uint64_t limit_, expected_ = 0, received_ = 0;
    SaveDigest digest_{};
    rom_detail::SHA256Stream hash_;
    int fd_ = -1;

    void discard() noexcept {
        if (fd_ >= 0)
            close(std::exchange(fd_, -1));
        if (!temporary_.empty() && unlink(temporary_.c_str()) == 0)
            temporary_.clear();
    }

    [[noreturn]] void fail(const char *message) {
        discard();
        received_ = 0;
        throw std::runtime_error(message);
    }

  public:
    ROMTransfer(const std::string &destination, uint64_t limit)
        : destination_(destination), limit_(limit) {
        rom_detail::validate(destination_, limit_);
    }
    ROMTransfer(const ROMTransfer &) = delete;
    ROMTransfer &operator=(const ROMTransfer &) = delete;
    ~ROMTransfer() { discard(); }

    void begin(uint64_t bytes, const SaveDigest &digest) {
        if (expected_ || !bytes || bytes > limit_)
            fail("Invalid ROM transfer size or duplicate offer");
        expected_ = bytes;
        digest_ = digest;
        // Use the destination volume for both the space check and atomic install.
        auto pattern = destination_.substr(0, destination_.find_last_of('/') + 1) + ".rom-XXXXXX";
        fd_ = mkstemp(pattern.data());
        if (fd_ < 0)
            fail("Cannot create temporary ROM file");
        temporary_.swap(pattern);

        struct statvfs space{};
        if (fstatvfs(fd_, &space) || !space.f_frsize)
            fail("Cannot check available space for ROM");
        if (space.f_bavail < 1 + (bytes - 1) / space.f_frsize)
            fail("Insufficient space for ROM");
    }

    void put(uint64_t offset, const Bytes &chunk) {
        if (fd_ < 0 || offset != received_ || offset >= expected_ ||
            chunk.size() != std::min<uint64_t>(SaveTransfer::chunkSize(), expected_ - offset))
            fail("Invalid ROM chunk order or length");

        size_t used = 0;
        while (used < chunk.size()) {
            ssize_t count = write(fd_, chunk.data() + used, chunk.size() - used);
            if (count < 0 && errno == EINTR)
                continue;
            if (count <= 0)
                fail("Cannot write ROM chunk");
            used += static_cast<size_t>(count);
        }
        if (!hash_.update(chunk))
            fail("Cannot hash ROM chunk");
        received_ += chunk.size();
    }

    uint64_t received() const { return received_; }
    bool complete() const { return expected_ && received_ == expected_; }

    void finish() {
        SaveDigest actual{};
        if (fd_ < 0 || !complete() || !hash_.finish(actual) || actual != digest_)
            fail("Incomplete ROM or SHA-256 mismatch");
        struct stat info{};
        if (fstat(fd_, &info) || info.st_size != static_cast<off_t>(expected_) || fsync(fd_) ||
            close(std::exchange(fd_, -1)))
            fail("Cannot finalize downloaded ROM");
#ifdef __APPLE__
        if (renamex_np(temporary_.c_str(), destination_.c_str(), RENAME_EXCL))
            fail("Cannot install ROM without replacing an existing file");
        temporary_.clear();
#else
        if (link(temporary_.c_str(), destination_.c_str()))
            fail("Cannot install ROM without replacing an existing file");
        discard();
#endif
    }
};
} // namespace emu
