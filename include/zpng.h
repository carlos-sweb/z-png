/*
 * zpng.h — Pure-Zig ISO/IEC 15948 PNG Decoder & Encoder C-ABI (v1)
 * https://github.com/carlos-sweb/z-png
 * License: MIT
 */

#ifndef ZPNG_H
#define ZPNG_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define ZPNG_ABI_VERSION 1u

typedef enum ZpngStatus {
    ZPNG_OK = 0,
    ZPNG_ERR_INVALID_SIGNATURE = 1,
    ZPNG_ERR_CORRUPT_CHUNK = 2,
    ZPNG_ERR_CRC_MISMATCH = 3,
    ZPNG_ERR_INVALID_IHDR = 4,
    ZPNG_ERR_MISSING_PLTE = 5,
    ZPNG_ERR_INVALID_PLTE = 6,
    ZPNG_ERR_INVALID_TRNS = 7,
    ZPNG_ERR_INVALID_ORDER = 8,
    ZPNG_ERR_UNKNOWN_CRITICAL_CHUNK = 9,
    ZPNG_ERR_ZLIB_ERROR = 10,
    ZPNG_ERR_ADLER32_MISMATCH = 11,
    ZPNG_ERR_LIMIT_EXCEEDED = 12,
    ZPNG_ERR_INVALID_ARGUMENT = 13,
    ZPNG_ERR_OUT_OF_MEMORY = 14
} ZpngStatus;

typedef enum ZpngColorType {
    ZPNG_COLOR_GRAY       = 0,
    ZPNG_COLOR_RGB        = 2,
    ZPNG_COLOR_INDEXED    = 3,
    ZPNG_COLOR_GRAY_ALPHA = 4,
    ZPNG_COLOR_RGBA       = 6
} ZpngColorType;

typedef enum ZpngTargetFormat {
    ZPNG_FMT_NATIVE      = 0,
    ZPNG_FMT_RGBA8       = 1,
    ZPNG_FMT_RGB8        = 2,
    ZPNG_FMT_GRAY8       = 3,
    ZPNG_FMT_GRAY_ALPHA8 = 4
} ZpngTargetFormat;

typedef enum ZpngCompression {
    ZPNG_COMPRESS_NONE    = 0,
    ZPNG_COMPRESS_FAST    = 1,
    ZPNG_COMPRESS_DEFAULT = 2,
    ZPNG_COMPRESS_BEST    = 3
} ZpngCompression;

typedef enum ZpngFilter {
    ZPNG_FILTER_AUTO    = 0,
    ZPNG_FILTER_NONE    = 1,
    ZPNG_FILTER_SUB     = 2,
    ZPNG_FILTER_UP      = 3,
    ZPNG_FILTER_AVERAGE = 4,
    ZPNG_FILTER_PAETH   = 5
} ZpngFilter;

typedef struct ZpngInfo {
    uint32_t width;
    uint32_t height;
    uint8_t  bit_depth;      /* 1, 2, 4, 8, or 16 */
    uint8_t  color_type;     /* ZpngColorType */
    uint8_t  interlace;      /* 0 = none, 1 = adam7 */
    uint8_t  has_trns;       /* 0 or 1 */
    uint32_t gamma;          /* 0 if absent, else gamma * 100000 */
    uint32_t pixels_per_x;   /* pHYs X (0 if absent) */
    uint32_t pixels_per_y;   /* pHYs Y (0 if absent) */
    uint8_t  phys_unit;      /* 0 = unknown, 1 = meter */
} ZpngInfo;

typedef struct ZpngDecodeOptions {
    uint8_t  target_format;  /* ZpngTargetFormat (default: ZPNG_FMT_RGBA8) */
    uint32_t max_width;      /* 0 = default (16384) */
    uint32_t max_height;     /* 0 = default (16384) */
    size_t   max_memory;     /* 0 = default (256 MiB) */
} ZpngDecodeOptions;

typedef struct ZpngEncodeOptions {
    uint8_t        compression;  /* ZpngCompression (default: ZPNG_COMPRESS_DEFAULT) */
    uint8_t        filter;       /* ZpngFilter (default: ZPNG_FILTER_AUTO) */
    uint8_t        interlace;    /* 0 = none, 1 = adam7 */
    const uint8_t *palette;      /* optional RGB triplets for ZPNG_COLOR_INDEXED */
    uint16_t       palette_len;  /* byte length of palette (multiple of 3, 3..768) */
    const uint8_t *trns;         /* optional raw tRNS bytes */
    uint16_t       trns_len;     /* byte length of trns */
    uint32_t       gamma;        /* 0 = omit, else gamma * 100000 */
} ZpngEncodeOptions;

uint32_t    zpng_abi_version(void);
const char *zpng_version(void);
const char *zpng_status_message(ZpngStatus status);

/* Inspect header and ancillary metadata without decompressing pixels. */
ZpngStatus  zpng_inspect(const uint8_t *png, size_t png_len, ZpngInfo *out_info);

/* Decode PNG bytes into a newly allocated pixel buffer (free with zpng_free). */
ZpngStatus  zpng_decode(
    const uint8_t *png,
    size_t png_len,
    const ZpngDecodeOptions *opts,
    uint8_t **out_pixels,
    size_t *out_len,
    ZpngInfo *out_info
);

/* Encode raw pixels into a newly allocated PNG buffer (free with zpng_free). */
ZpngStatus  zpng_encode(
    const uint8_t *pixels,
    size_t pixels_len,
    uint32_t width,
    uint32_t height,
    uint8_t color_type,
    uint8_t bit_depth,
    const ZpngEncodeOptions *opts,
    uint8_t **out_png,
    size_t *out_len
);

/* Free any buffer returned by zpng_decode or zpng_encode. */
void        zpng_free(uint8_t *ptr, size_t len);

#ifdef __cplusplus
}
#endif

#endif /* ZPNG_H */
