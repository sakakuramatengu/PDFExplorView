// BookExView read-only integration; UnRAR is used for extraction only.
// See UnRAR's license included with the application.
#include "RARBookBridge.h"
#include <algorithm>
#include <codecvt>
#include <cstring>
#include <cwchar>
#include <locale>
#include <memory>
#include <mutex>
#include <string>
#include <vector>
#ifndef _UNIX
#define _UNIX
#endif
#include "dll.hpp"

namespace {
constexpr size_t maxBytes = 64u * 1024 * 1024;
constexpr size_t maxEntries = 50000;
// UnRAR contains shared error handling state; serialize all its calls.
std::mutex rarLock;
struct Entry {
    std::string name; // Empty for directories and special entries.
    uint64_t size;
    bool encrypted;
};
struct Context {
    const char *password;
    std::wstring widePassword;
    bool passwordRequested = false;
    bool limit = false;
    bool capture = false;
    bool passwordRejected = false;
    unsigned requests = 0;
    std::vector<uint8_t> bytes;
    explicit Context(const char *p) : password(p) {
        if (p) widePassword = std::wstring_convert<std::codecvt_utf8<wchar_t>>().from_bytes(p);
    }
};
int callback(UINT message, LPARAM user, LPARAM p1, LPARAM p2) {
    auto &ctx = *reinterpret_cast<Context *>(user);
    try {
        switch (message) {
        case UCM_NEEDPASSWORDW:
        case UCM_NEEDPASSWORD: {
            ctx.passwordRequested = true;
            if (!ctx.password || !*ctx.password || p2 <= 0 || !p1 || ++ctx.requests > 4) {
                ctx.passwordRejected = true;
                return -1;
            }
            size_t cap = static_cast<size_t>(p2);
            if (message == UCM_NEEDPASSWORDW) {
                if (ctx.widePassword.size() >= cap) { ctx.passwordRejected = true; return -1; }
                std::wmemcpy(reinterpret_cast<wchar_t *>(p1), ctx.widePassword.c_str(), ctx.widePassword.size() + 1);
            } else {
                size_t n = std::strlen(ctx.password);
                if (n >= cap) { ctx.passwordRejected = true; return -1; }
                std::memcpy(reinterpret_cast<char *>(p1), ctx.password, n + 1);
            }
            return 1;
        }
        case UCM_PROCESSDATA:
            if (!ctx.capture) return 1; // Solid archive: discard preceding files.
            if (p2 < 0 || (p2 > 0 && !p1) || static_cast<size_t>(p2) > maxBytes - ctx.bytes.size()) {
                ctx.limit = true; return -1;
            }
            if (p2 > 0) {
                const auto *ptr = reinterpret_cast<const uint8_t *>(p1);
                ctx.bytes.insert(ctx.bytes.end(), ptr, ptr + p2);
            }
            return 1;
        case UCM_LARGEDICT:
            ctx.limit = true; return -1;
        case UCM_CHANGEVOLUME:
        case UCM_CHANGEVOLUMEW:
            return -1; // Never discover other files outside the authorized archive.
        default:
            return 0;
        }
    } catch (...) {
        ctx.limit = true;
        return -1;
    }
}

int resultCode(int code, const Context &ctx, bool encrypted = false) {
    if (ctx.limit || code == ERAR_NO_MEMORY || code == ERAR_LARGE_DICT) return BEV_RAR_LIMIT;
    if (ctx.passwordRejected || code == ERAR_MISSING_PASSWORD || code == ERAR_BAD_PASSWORD ||
        ((ctx.passwordRequested || encrypted) && (code == ERAR_BAD_DATA || code == ERAR_BAD_ARCHIVE || code == ERAR_UNKNOWN)))
        return BEV_RAR_PASSWORD;
    return code == ERAR_SUCCESS ? BEV_RAR_OK : BEV_RAR_INVALID;
}
struct Handle {
    HANDLE value = nullptr;
    ~Handle() { if (value) RARCloseArchive(value); }
};
bool open(Handle &handle, Context &ctx, const char *path, unsigned mode, int &status) {
    RAROpenArchiveDataEx options{};
    std::wstring widePath = std::wstring_convert<std::codecvt_utf8<wchar_t>>().from_bytes(path);
    options.ArcNameW = &widePath[0];
    options.OpenMode = mode;
    // Install callback before opening: RAR5 encrypted headers may request a
    // password during RAROpenArchiveEx itself.
    options.Callback = callback;
    options.UserData = reinterpret_cast<LPARAM>(&ctx);
    handle.value = RAROpenArchiveEx(&options);
    if (!handle.value || options.OpenResult != ERAR_SUCCESS) {
        status = resultCode(static_cast<int>(options.OpenResult), ctx);
        if (status == BEV_RAR_OK) status = BEV_RAR_INVALID;
        return false;
    }
    if (options.Flags & ROADF_VOLUME) { status = BEV_RAR_VOLUME; return false; }
    if ((options.Flags & ROADF_ENCHEADERS) && (!ctx.password || !*ctx.password)) {
        status = BEV_RAR_PASSWORD; return false;
    }
    return true;
}
bool regular(const RARHeaderDataEx &h) {
    return !(h.Flags & (RHDF_DIRECTORY | RHDF_SPLITBEFORE | RHDF_SPLITAFTER)) && h.RedirType == 0;
}
std::string name(const RARHeaderDataEx &h) {
    if (!regular(h)) return {};
    // Wide filenames preserve Unicode and avoid locale-dependent decoding.
    const size_t n = sizeof(h.FileNameW) / sizeof(h.FileNameW[0]);
    size_t length = 0;
    while (length < n && h.FileNameW[length]) ++length;
    if (length == n) return {};
    return std::wstring_convert<std::codecvt_utf8<wchar_t>>().to_bytes(h.FileNameW, h.FileNameW + length);
}
uint64_t size(const RARHeaderDataEx &h) {
    return (uint64_t(h.UnpSizeHigh) << 32) | h.UnpSize;
}
}

struct BEVRarList { std::vector<Entry> entries; };
struct BEVRarData { std::vector<uint8_t> bytes; };

extern "C" BEVRarList *bev_rar_list(const char *path, const char *password, int *out) {
    std::lock_guard<std::mutex> lock(rarLock);
    if (!out || !path || !*path) return nullptr;
    *out = BEV_RAR_INVALID;
    try {
        Context ctx(password);
        Handle handle;
        if (!open(handle, ctx, path, RAR_OM_LIST, *out)) return nullptr;
        std::unique_ptr<BEVRarList> list(new BEVRarList);
        for (;;) {
            RARHeaderDataEx h{};
            int code = RARReadHeaderEx(handle.value, &h);
            if (code == ERAR_END_ARCHIVE) break;
            if (code != ERAR_SUCCESS) { *out = resultCode(code, ctx); return nullptr; }
            if (list->entries.size() >= maxEntries) { *out = BEV_RAR_LIMIT; return nullptr; }
            list->entries.push_back({name(h), size(h), bool(h.Flags & RHDF_ENCRYPTED)});
            code = RARProcessFile(handle.value, RAR_SKIP, nullptr, nullptr);
            if (code != ERAR_SUCCESS) { *out = resultCode(code, ctx); return nullptr; }
        }
        *out = BEV_RAR_OK;
        return list.release();
    } catch (const std::bad_alloc &) { *out = BEV_RAR_LIMIT; }
      catch (...) { *out = BEV_RAR_INVALID; }
    return nullptr;
}
extern "C" size_t bev_rar_count(const BEVRarList *p) { return p ? p->entries.size() : 0; }
extern "C" const char *bev_rar_name(const BEVRarList *p, size_t i) { return p && i < p->entries.size() ? p->entries[i].name.c_str() : nullptr; }
extern "C" uint64_t bev_rar_size(const BEVRarList *p, size_t i) { return p && i < p->entries.size() ? p->entries[i].size : 0; }
extern "C" int bev_rar_encrypted(const BEVRarList *p, size_t i) { return p && i < p->entries.size() && p->entries[i].encrypted; }
extern "C" void bev_rar_free_list(BEVRarList *p) { delete p; }

extern "C" BEVRarData *bev_rar_extract(const char *path, const char *password, size_t target, const char *expected, int *out) {
    std::lock_guard<std::mutex> lock(rarLock);
    if (!out || !path || !*path || !expected || target >= maxEntries) return nullptr;
    *out = BEV_RAR_INVALID;
    try {
        Context ctx(password);
        Handle handle;
        if (!open(handle, ctx, path, RAR_OM_EXTRACT, *out)) return nullptr;
        for (size_t i = 0; i <= target; ++i) {
            RARHeaderDataEx h{};
            int code = RARReadHeaderEx(handle.value, &h);
            if (code != ERAR_SUCCESS) { *out = resultCode(code, ctx); return nullptr; }
            bool encrypted = h.Flags & RHDF_ENCRYPTED;
            if (i == target) {
                if (!regular(h) || name(h) != expected) return nullptr;
                if (size(h) > maxBytes || h.DictSize > 128u * 1024) { *out = BEV_RAR_LIMIT; return nullptr; }
                if (encrypted && (!password || !*password)) { *out = BEV_RAR_PASSWORD; return nullptr; }
                ctx.capture = true;
                // RAR_TEST validates integrity and delivers decoded bytes in the
                // callback without extracting to a filesystem destination.
                code = RARProcessFile(handle.value, RAR_TEST, nullptr, nullptr);
                if (code != ERAR_SUCCESS) { *out = resultCode(code, ctx, encrypted); return nullptr; }
                if (ctx.limit || ctx.bytes.size() != size(h)) { *out = ctx.limit ? BEV_RAR_LIMIT : BEV_RAR_INVALID; return nullptr; }
                std::unique_ptr<BEVRarData> data(new BEVRarData);
                data->bytes.swap(ctx.bytes);
                *out = BEV_RAR_OK;
                return data.release();
            }
            // UnRAR must decode preceding entries for a solid RAR. Bound their
            // dictionary too; no preceding entry's bytes are retained.
            if (h.DictSize > 128u * 1024) { *out = BEV_RAR_LIMIT; return nullptr; }
            code = RARProcessFile(handle.value, RAR_SKIP, nullptr, nullptr);
            if (code != ERAR_SUCCESS) { *out = resultCode(code, ctx, encrypted); return nullptr; }
        }
    } catch (const std::bad_alloc &) { *out = BEV_RAR_LIMIT; }
      catch (...) { *out = BEV_RAR_INVALID; }
    return nullptr;
}
extern "C" const uint8_t *bev_rar_bytes(const BEVRarData *p) { return p && !p->bytes.empty() ? p->bytes.data() : nullptr; }
extern "C" size_t bev_rar_length(const BEVRarData *p) { return p ? p->bytes.size() : 0; }
extern "C" void bev_rar_free_data(BEVRarData *p) { delete p; }
