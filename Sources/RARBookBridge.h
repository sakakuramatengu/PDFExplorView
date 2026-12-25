#ifndef BOOKEXVIEW_RAR_BRIDGE_H
#define BOOKEXVIEW_RAR_BRIDGE_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// Status codes are independent of the UnRAR ABI.
enum { BEV_RAR_OK = 0, BEV_RAR_PASSWORD = 1, BEV_RAR_INVALID = 2,
       BEV_RAR_LIMIT = 3, BEV_RAR_VOLUME = 4 };
typedef struct BEVRarList BEVRarList;
typedef struct BEVRarData BEVRarData;

// All names/data remain in memory. No archive paths are written to disk.
BEVRarList *bev_rar_list(const char *path, const char *password, int *status);
size_t bev_rar_count(const BEVRarList *list);
const char *bev_rar_name(const BEVRarList *list, size_t index);
uint64_t bev_rar_size(const BEVRarList *list, size_t index);
int bev_rar_encrypted(const BEVRarList *list, size_t index);
void bev_rar_free_list(BEVRarList *list);
BEVRarData *bev_rar_extract(const char *path, const char *password, size_t index, const char *expected_name, int *status);
const uint8_t *bev_rar_bytes(const BEVRarData *data);
size_t bev_rar_length(const BEVRarData *data);
void bev_rar_free_data(BEVRarData *data);
#ifdef __cplusplus
}
#endif
#endif
