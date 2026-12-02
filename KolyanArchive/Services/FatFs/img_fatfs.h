
#ifndef IMG_FATFS_H
#define IMG_FATFS_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

int img_fatfs_format(const char *path, uint64_t image_size);
int img_fatfs_open_existing(const char *image_path);
int img_fatfs_list_directory(
    const char *directory_path,
    char *output,
    uint32_t output_capacity
);

int img_fatfs_begin(
    const char *image_path,
    uint64_t image_size
);

int img_fatfs_add_directory(const char *destination_path);

int img_fatfs_extract_file(
    const char *source_path,
    const char *destination_path
);

int img_fatfs_add_file(
    const char *source_path,
    const char *destination_path
);

void img_fatfs_finish(void);

#ifdef __cplusplus
}
#endif

#endif
