#include "CPictureFiles.h"
#include <limits.h>

#define STB_IMAGE_IMPLEMENTATION
#define STB_IMAGE_STATIC
#define STBI_ONLY_JPEG
#define STBI_ONLY_PNG
#define STBI_ONLY_HDR
#define STBI_NO_STDIO
#define STBI_FAILURE_USERMSG
#define STBI_MAX_DIMENSIONS 32768
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wunused-function"
#include "stb_image.h"
#pragma GCC diagnostic pop

void *pictureRead(const unsigned char *file, size_t count, int channels, int fine, int *width, int *height, const char **why) {
  if (count > INT_MAX) {
    *why = "The file is too large";
    return NULL;
  }
  // For one number the file's first is wanted, not stb's grey mix: all that the file has is read, and the rest dropped. Without any it is the last: how much of a point is there.
  int cover = channels == 0, first = fine || cover || channels == 1, found = 0;
  void *numbers = fine ? (void *)stbi_load_16_from_memory(file, (int)count, width, height, &found, 0)
                       : (void *)stbi_load_from_memory(file, (int)count, width, height, &found, first ? 0 : channels);
  if (!numbers) {
    *why = stbi_failure_reason();
    return NULL;
  }
  size_t points = (size_t)*width * (size_t)*height;
  if (cover) {
    stbi_uc *values = numbers;
    for (size_t i = 0; i < points; i++) values[i] = found == 2 || found == 4 ? values[i * found + found - 1] : 255;
  } else if (fine) {
    stbi_us *values = numbers;
    for (size_t i = 0; found > 1 && i < points; i++) values[i] = values[i * found];
  } else if (first) {
    stbi_uc *values = numbers;
    for (size_t i = 0; found > 1 && i < points; i++) values[i] = values[i * found];
  } else if (channels == 4) {
    stbi_uc *values = numbers;
    for (size_t i = 0; i < points; i++) values[i * 4 + 3] = 255;
  }
  return numbers;
}

float *pictureLight(const unsigned char *file, size_t count, int *width, int *height, const char **why) {
  int found = 0;
  float *light = count <= INT_MAX && stbi_is_hdr_from_memory(file, (int)count) ? stbi_loadf_from_memory(file, (int)count, width, height, &found, 4) : NULL;
  if (!light) *why = "It has no light in it";
  return light;
}

void pictureFree(void *numbers) { stbi_image_free(numbers); }

int pictureUnpack(unsigned char *out, int size, const unsigned char *packed, int count) {
  return stbi_zlib_decode_buffer((char *)out, size, (const char *)packed, count);
}

int pictureSize(const unsigned char *file, size_t count, int *width, int *height, int *channels) {
  return count <= INT_MAX && stbi_info_from_memory(file, (int)count, width, height, channels);
}
