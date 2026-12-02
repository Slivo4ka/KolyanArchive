
#include "ff.h"
#include "diskio_image.h"
#include "img_fatfs.h"

#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define IMG_COPY_BUFFER_SIZE 65536

static FATFS active_filesystem;
static int filesystem_is_mounted = 0;

static int format_image(const char *path, uint64_t image_size) {
    BYTE work[FF_MAX_SS];

    LBA_t partitions[4] = { 100, 0, 0, 0 };

    MKFS_PARM options = {
        FM_FAT32,
        2,
        0,
        0,
        0
    };

    if (path == NULL || image_size < 40ULL * 1024 * 1024) {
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
        return 100 + (int)result;
    }

    result = f_mkfs("0:", &options, work, sizeof(work));

    if (result != FR_OK) {
        return 200 + (int)result;
    }

    return 0;
}

int img_fatfs_format(const char *path, uint64_t image_size) {
    int result = format_image(path, image_size);

    diskio_close_image();

    return result;
}

int img_fatfs_begin(
    const char *image_path,
    uint64_t image_size
) {
    if (filesystem_is_mounted) {
        img_fatfs_finish();
    }

    int result = format_image(image_path, image_size);

    if (result != 0) {
        diskio_close_image();
        return result;
    }

    FRESULT mount_result = f_mount(
        &active_filesystem,
        "0:",
        1
    );

    if (mount_result != FR_OK) {
        diskio_close_image();
        return 600 + (int)mount_result;
    }

    filesystem_is_mounted = 1;

    return 0;
}

int img_fatfs_open_existing(const char *image_path) {

    if (image_path == NULL) {
        return -1;
    }

    if (filesystem_is_mounted) {
        img_fatfs_finish();
    }

    int result = diskio_open_existing_image(image_path);

    if (result != 0) {
        return -2;
    }

    FRESULT mount_result = f_mount(
        &active_filesystem,
        "0:",
        1
    );

    if (mount_result != FR_OK) {
        diskio_close_image();
        return 600 + (int)mount_result;
    }

    filesystem_is_mounted = 1;

    return 0;
}

int img_fatfs_list_directory(
    const char *directory_path,
    char *output,
    uint32_t output_capacity
) {
    if (!filesystem_is_mounted ||
        directory_path == NULL ||
        output == NULL ||
        output_capacity == 0) {
        return -1;
    }

    DIR directory;
    FILINFO info;

    FRESULT result = f_opendir(&directory, directory_path);

    if (result != FR_OK) {
        return 1000 + (int)result;
    }

    uint32_t used = 0;
    output[0] = '\0';

    while (1) {

        result = f_readdir(&directory, &info);

        if (result != FR_OK) {
            f_closedir(&directory);
            return 1100 + (int)result;
        }

        if (info.fname[0] == '\0') {
            break;
        }

        if (strcmp(info.fname, ".") == 0 ||
            strcmp(info.fname, "..") == 0) {
            continue;
        }

        int is_directory = (info.fattrib & AM_DIR) != 0;

        int written = snprintf(
            output + used,
            output_capacity - used,
            "%c\t%s\t%llu\n",
            is_directory ? 'D' : 'F',
            info.fname,
            (unsigned long long)(is_directory ? 0 : info.fsize)
        );

        if (written < 0 ||
            (uint32_t)written >= output_capacity - used) {
            f_closedir(&directory);
            output[used] = '\0';
            return -2;
        }

        used += (uint32_t)written;
    }

    result = f_closedir(&directory);

    if (result != FR_OK) {
        return 1200 + (int)result;
    }

    return (int)used;
}

int img_fatfs_extract_file(
    const char *source_path,
    const char *destination_path
) {
    if (!filesystem_is_mounted ||
        source_path == NULL ||
        destination_path == NULL) {
        return -1;
    }

    FIL source;

    FRESULT result = f_open(
        &source,
        source_path,
        FA_READ
    );

    if (result != FR_OK) {
        return 1300 + (int)result;
    }

    FILE *destination = fopen(destination_path, "wb");

    if (destination == NULL) {
        f_close(&source);
        return -10;
    }

    BYTE buffer[IMG_COPY_BUFFER_SIZE];
    int status = 0;

    while (1) {
        UINT bytes_read = 0;

        result = f_read(
            &source,
            buffer,
            sizeof(buffer),
            &bytes_read
        );

        if (result != FR_OK) {
            status = 1400 + (int)result;
            break;
        }

        if (bytes_read > 0) {
            size_t bytes_written = fwrite(
                buffer,
                1,
                bytes_read,
                destination
            );

            if (bytes_written != bytes_read) {
                status = -11;
                break;
            }
        }

        if (bytes_read == 0) {
            break;
        }
    }

    if (f_close(&source) != FR_OK && status == 0) {
        status = -12;
    }

    if (fclose(destination) != 0 && status == 0) {
        status = -13;
    }

    if (status != 0) {
        remove(destination_path);
    }

    return status;
}

int img_fatfs_add_directory(const char *destination_path) {
    if (!filesystem_is_mounted || destination_path == NULL) {
        return -1;
    }

    FRESULT result = f_mkdir(destination_path);

    if (result != FR_OK) {
        return 700 + (int)result;
    }

    return 0;
}

int img_fatfs_add_file(
    const char *source_path,
    const char *destination_path
) {
    if (!filesystem_is_mounted ||
        source_path == NULL ||
        destination_path == NULL) {
        return -1;
    }

    FILE *source = fopen(source_path, "rb");

    if (source == NULL) {
        return -10;
    }

    FIL destination;

    FRESULT result = f_open(
        &destination,
        destination_path,
        FA_WRITE | FA_CREATE_ALWAYS
    );

    if (result != FR_OK) {
        fclose(source);
        return 800 + (int)result;
    }

    BYTE buffer[IMG_COPY_BUFFER_SIZE];
    int status = 0;

    while (1) {
        size_t bytes_read = fread(
            buffer,
            1,
            sizeof(buffer),
            source
        );

        if (bytes_read > 0) {
            UINT bytes_written = 0;

            result = f_write(
                &destination,
                buffer,
                (UINT)bytes_read,
                &bytes_written
            );

            if (result != FR_OK || bytes_written != bytes_read) {
                status = 900 + (int)result;
                break;
            }
        }

        if (bytes_read < sizeof(buffer)) {
            if (ferror(source)) {
                status = -11;
            }
            break;
        }
    }

    if (f_close(&destination) != FR_OK && status == 0) {
        status = -12;
    }

    fclose(source);

    return status;
}

void img_fatfs_finish(void) {
    if (filesystem_is_mounted) {
        f_unmount("0:");
        filesystem_is_mounted = 0;
    }

    diskio_close_image();
}
