#ifndef IMG_FATFS_H
#define IMG_FATFS_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

int img_fatfs_format(const char *path, uint64_t image_size);

#ifdef __cplusplus
}
#endif

#endif