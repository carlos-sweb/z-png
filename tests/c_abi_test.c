#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "zpng.h"

int main(void) {
    assert(zpng_abi_version() == ZPNG_ABI_VERSION);
    printf("z-png C-ABI v%u (%s)\n", zpng_abi_version(), zpng_version());

    /* 2x2 RGBA test image */
    const uint8_t rgba[16] = {
        255,   0,   0, 255,   0, 255,   0, 255,
          0,   0, 255, 255, 255, 255,   0, 128
    };

    uint8_t *png_buf = NULL;
    size_t png_len = 0;
    ZpngEncodeOptions enc_opts = {
        .compression = ZPNG_COMPRESS_DEFAULT,
        .filter = ZPNG_FILTER_AUTO,
        .interlace = 0,
        .palette = NULL,
        .palette_len = 0,
        .trns = NULL,
        .trns_len = 0,
        .gamma = 45455
    };

    ZpngStatus st = zpng_encode(
        rgba, sizeof(rgba), 2, 2,
        ZPNG_COLOR_RGBA, 8, &enc_opts,
        &png_buf, &png_len
    );
    assert(st == ZPNG_OK);
    assert(png_buf != NULL && png_len > 32);

    ZpngInfo info;
    st = zpng_inspect(png_buf, png_len, &info);
    assert(st == ZPNG_OK);
    assert(info.width == 2 && info.height == 2);
    assert(info.color_type == ZPNG_COLOR_RGBA && info.bit_depth == 8);
    assert(info.gamma == 45455);

    uint8_t *dec_buf = NULL;
    size_t dec_len = 0;
    ZpngDecodeOptions dec_opts = {
        .target_format = ZPNG_FMT_RGBA8,
        .max_width = 4096,
        .max_height = 4096,
        .max_memory = 16 * 1024 * 1024
    };
    st = zpng_decode(png_buf, png_len, &dec_opts, &dec_buf, &dec_len, &info);
    assert(st == ZPNG_OK);
    assert(dec_len == sizeof(rgba));
    assert(memcmp(dec_buf, rgba, sizeof(rgba)) == 0);

    zpng_free(dec_buf, dec_len);
    zpng_free(png_buf, png_len);

    /* Negative check */
    const uint8_t bad[8] = { 0, 1, 2, 3, 4, 5, 6, 7 };
    st = zpng_inspect(bad, sizeof(bad), &info);
    assert(st == ZPNG_ERR_INVALID_SIGNATURE);

    printf("C-ABI roundtrip OK (%zu PNG bytes)!\n", png_len);
    return 0;
}
