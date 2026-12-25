#ifndef BEV_ZIP_FAST_H
#define BEV_ZIP_FAST_H
#include <stdint.h>
int bev_zip_decode(const uint8_t *src, uint32_t packed, uint8_t *dst, uint32_t size, int method, uint32_t crc);
#endif
