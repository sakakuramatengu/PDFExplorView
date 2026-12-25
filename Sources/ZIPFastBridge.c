#include "ZIPFastBridge.h"
#include <zlib.h>
#include <string.h>
int bev_zip_decode(const uint8_t *src, uint32_t packed, uint8_t *dst, uint32_t size, int method, uint32_t crc) {
    if (!src || !dst || !packed || !size) return 0;
    if (method == 0) {
        if (packed != size) return 0;
        memcpy(dst, src, size);
    } else if (method == 8) {
        z_stream s = {0};
        s.next_in = (Bytef *)src; s.avail_in = packed;
        s.next_out = dst; s.avail_out = size;
        if (inflateInit2(&s, -MAX_WBITS) != Z_OK) return 0;
        int result = inflate(&s, Z_FINISH);
        int valid = result == Z_STREAM_END && s.total_out == size && s.total_in == packed;
        inflateEnd(&s);
        if (!valid) return 0;
    } else return 0;
    return crc32(0, dst, size) == crc;
}
