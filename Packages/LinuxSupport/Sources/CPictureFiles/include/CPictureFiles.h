/* JPEG and PNG files as numbers: a thin layer over stb_image.h, whose own header Swift never sees. */
#pragma once
#include <stddef.h>

#pragma clang assume_nonnull begin

/// The numbers of a JPEG or PNG file: `channels` of 8 bits for each point, or with `fine` one of 16 bits, the file's first. NULL when it cannot be read; `why` then says why (a static text).
/// Freed with pictureFree.
void *_Nullable pictureRead(const unsigned char *file, size_t count, int channels, int fine, int *width, int *height, const char *_Nullable *_Nonnull why);
/// The light in a Radiance HDR file: four floats for each point, the last 1. NULL when it cannot be read.
float *_Nullable pictureLight(const unsigned char *file, size_t count, int *width, int *height, const char *_Nullable *_Nonnull why);
void pictureFree(void *_Nullable numbers);
/// The size and how many numbers each point has, without reading the rest. 0 when it is no JPEG, PNG or HDR.
int pictureSize(const unsigned char *file, size_t count, int *width, int *height, int *channels);

#pragma clang assume_nonnull end
