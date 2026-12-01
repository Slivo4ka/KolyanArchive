
#ifndef DISKIO_IMAGE_H
#define DISKIO_IMAGE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

int diskio_open_image(const char *path, uint64_t size);
void diskio_close_image(void);

#ifdef __cplusplus
}
#endif

#endif
