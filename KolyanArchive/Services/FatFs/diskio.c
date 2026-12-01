
#include "ff.h"
#include "diskio.h"
#include "diskio_image.h"

#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#include <stdint.h>
#include <errno.h>
#include <limits.h>

static int image_fd = -1;
static uint64_t image_size = 0;
static uint32_t image_sector_count = 0;
static int image_read_only = 0;

/* Logical drive 0 uses partition 1 on physical drive 0. */
#if FF_MULTI_PARTITION
PARTITION VolToPart[FF_VOLUMES] = {
    {0, 1}
};
#endif

int diskio_open_image(const char *path, uint64_t size)
{
    if (!path || size < 512 || size % 512 != 0) {
        return -1;
    }

    if (size / 512 > UINT32_MAX) {
        return -1;
    }

    if (image_fd >= 0) {
        close(image_fd);
        image_fd = -1;
    }

    image_fd = open(path, O_RDWR | O_CREAT | O_TRUNC, 0600);

    if (image_fd < 0) {
        return -1;
    }
    
    image_read_only = 0;

    if (ftruncate(image_fd, (off_t)size) != 0) {
        close(image_fd);
        image_fd = -1;
        return -1;
    }

    image_size = size;
    image_sector_count = (uint32_t)(size / 512);

    return 0;
}

int diskio_open_existing_image(const char *path)
{
    if (!path) {
        return -1;
    }

    if (image_fd >= 0) {
        close(image_fd);
        image_fd = -1;
    }

    struct stat file_info;

    if (stat(path, &file_info) != 0) {
        return -1;
    }

    if (!S_ISREG(file_info.st_mode) ||
        file_info.st_size < 512 ||
        file_info.st_size % 512 != 0) {
        return -1;
    }

    uint64_t size = (uint64_t)file_info.st_size;

    if (size / 512 > UINT32_MAX) {
        return -1;
    }

    image_fd = open(path, O_RDONLY);

    if (image_fd < 0) {
        return -1;
    }

    image_size = size;
    image_sector_count = (uint32_t)(size / 512);
    image_read_only = 1;

    return 0;
}

void diskio_close_image(void)
{
    if (image_fd >= 0) {
        fsync(image_fd);
        close(image_fd);
        image_fd = -1;
    }

    image_size = 0;
    image_sector_count = 0;
    image_read_only = 0;
}

DSTATUS disk_initialize(BYTE pdrv)
{
    if (pdrv != 0 || image_fd < 0) {
        return STA_NOINIT;
    }

    return 0;
}

DSTATUS disk_status(BYTE pdrv)
{
    if (pdrv != 0 || image_fd < 0) {
        return STA_NOINIT;
    }

    return 0;
}

DRESULT disk_read(
    BYTE pdrv,
    BYTE *buff,
    LBA_t sector,
    UINT count
)
{
    if (pdrv != 0 || image_fd < 0) {
        return RES_NOTRDY;
    }

    if (!buff || count == 0) {
        return RES_PARERR;
    }

    uint64_t offset = (uint64_t)sector * 512;
    uint64_t length = (uint64_t)count * 512;

    if (offset > image_size || length > image_size - offset) {
        return RES_PARERR;
    }

    size_t remaining = (size_t)length;
    BYTE *cursor = buff;

    while (remaining > 0) {
        ssize_t result = pread(
            image_fd,
            cursor,
            remaining,
            (off_t)offset
        );

        if (result < 0) {
            if (errno == EINTR) continue;
            return RES_ERROR;
        }

        if (result == 0) {
            return RES_ERROR;
        }

        cursor += result;
        offset += (uint64_t)result;
        remaining -= (size_t)result;
    }

    return RES_OK;
}

DRESULT disk_write(
    BYTE pdrv,
    const BYTE *buff,
    LBA_t sector,
    UINT count
)
{
    if (pdrv != 0 || image_fd < 0) {
        return RES_NOTRDY;
    }
    
    if (image_read_only) {
        return RES_WRPRT;
    }

    if (!buff || count == 0) {
        return RES_PARERR;
    }

    uint64_t offset = (uint64_t)sector * 512;
    uint64_t length = (uint64_t)count * 512;

    if (offset > image_size || length > image_size - offset) {
        return RES_PARERR;
    }

    size_t remaining = (size_t)length;
    const BYTE *cursor = buff;

    while (remaining > 0) {
        ssize_t result = pwrite(
            image_fd,
            cursor,
            remaining,
            (off_t)offset
        );

        if (result < 0) {
            if (errno == EINTR) continue;
            return RES_ERROR;
        }

        if (result == 0) {
            return RES_ERROR;
        }

        cursor += result;
        offset += (uint64_t)result;
        remaining -= (size_t)result;
    }

    return RES_OK;
}

DRESULT disk_ioctl(
    BYTE pdrv,
    BYTE cmd,
    void *buff
)
{
    if (pdrv != 0 || image_fd < 0) {
        return RES_NOTRDY;
    }

    switch (cmd) {
        case CTRL_SYNC:
            return fsync(image_fd) == 0
                ? RES_OK
                : RES_ERROR;

        case GET_SECTOR_COUNT:
            if (!buff) return RES_PARERR;
            *(LBA_t *)buff = image_sector_count;
            return RES_OK;

        case GET_SECTOR_SIZE:
            if (!buff) return RES_PARERR;
            *(WORD *)buff = 512;
            return RES_OK;

        case GET_BLOCK_SIZE:
            if (!buff) return RES_PARERR;
            *(DWORD *)buff = 1;
            return RES_OK;

        default:
            return RES_PARERR;
    }
}
