#include "ff.h"
#include "diskio_image.h"
#include "img_fatfs.h"

#include <stdint.h>

int img_fatfs_format(const char *path, uint64_t image_size) {
    BYTE work[FF_MAX_SS];

    LBA_t partitions[4] = {
        100,
        0,
        0,
        0
    };

    MKFS_PARM options = {
        FM_FAT32,
        2,
        0,
        0,
        0
    };

    if (path == 0 || image_size < 40ULL * 1024 * 1024) {
        return -1;
    }

    if (image_size % FF_MAX_SS != 0) {
        return -1;
    }

    if (diskio_open_image(path, image_size) != 0) {
        return -2;
    }

    FRESULT result = f_fdisk(0, partitions, work);

    if (result != FR_OK) {
        diskio_close_image();
        return 100 + (int)result;
    }

    result = f_mkfs("0:", &options, work, sizeof(work));

    if (result != FR_OK) {
        diskio_close_image();
        return 200 + (int)result;
    }

    diskio_close_image();

    return 0;
}