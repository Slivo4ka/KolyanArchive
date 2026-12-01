
#include "ff.h"
#include "diskio_image.h"
#include "img_fatfs.h"

#include <stdint.h>
#include <stdio.h>
#include <string.h>
#define DIR POSIX_DIR
#include <dirent.h>
#undef DIR
#include <sys/stat.h>
#include <limits.h>

#define IMG_COPY_BUFFER_SIZE 65536
#define IMG_MAX_DEPTH 128
#define IMG_PATH_SIZE 4096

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

static int copy_file_to_fat(
    const char *source_path,
    const char *destination_path
) {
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
        return 300 + (int)result;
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
                status = 400 + (int)result;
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

static int copy_directory_to_fat(
    const char *source_path,
    const char *destination_path,
    int depth
) {
    if (depth > IMG_MAX_DEPTH) {
        return -20;
    }

    POSIX_DIR *directory = opendir(source_path);

    if (directory == NULL) {
        return -21;
    }

    struct dirent *entry;
    int status = 0;

    while ((entry = readdir(directory)) != NULL) {
        if (strcmp(entry->d_name, ".") == 0 ||
            strcmp(entry->d_name, "..") == 0) {
            continue;
        }

        char source_child[IMG_PATH_SIZE];
        char destination_child[IMG_PATH_SIZE];

        int source_length = snprintf(
            source_child,
            sizeof(source_child),
            "%s/%s",
            source_path,
            entry->d_name
        );

        int destination_length = snprintf(
            destination_child,
            sizeof(destination_child),
            "%s/%s",
            destination_path,
            entry->d_name
        );

        if (source_length < 0 ||
            source_length >= sizeof(source_child) ||
            destination_length < 0 ||
            destination_length >= sizeof(destination_child)) {
            status = -22;
            break;
        }

        struct stat info;

        if (lstat(source_child, &info) != 0) {
            status = -23;
            break;
        }

        if (S_ISLNK(info.st_mode)) {
            status = -24;
            break;
        }

        if (S_ISDIR(info.st_mode)) {
            FRESULT result = f_mkdir(destination_child);

            if (result != FR_OK) {
                status = 500 + (int)result;
                break;
            }

            status = copy_directory_to_fat(
                source_child,
                destination_child,
                depth + 1
            );

            if (status != 0) {
                break;
            }
        } else if (S_ISREG(info.st_mode)) {
            if ((uint64_t)info.st_size > UINT32_MAX) {
                status = -25;
                break;
            }

            status = copy_file_to_fat(
                source_child,
                destination_child
            );

            if (status != 0) {
                break;
            }
        } else {
            status = -26;
            break;
        }
    }

    closedir(directory);

    return status;
}

int img_fatfs_create(
    const char *image_path,
    uint64_t image_size,
    const char *source_folder
) {
    if (image_path == NULL || source_folder == NULL) {
        return -1;
    }

    struct stat source_info;

    if (lstat(source_folder, &source_info) != 0 ||
        !S_ISDIR(source_info.st_mode)) {
        return -2;
    }

    int result = format_image(image_path, image_size);

    if (result != 0) {
        diskio_close_image();
        return result;
    }

    FATFS filesystem;

    FRESULT mount_result = f_mount(&filesystem, "0:", 1);

    if (mount_result != FR_OK) {
        diskio_close_image();
        return 600 + (int)mount_result;
    }

    result = copy_directory_to_fat(
        source_folder,
        "0:",
        0
    );

    f_unmount("0:");
    diskio_close_image();

    return result;
}
