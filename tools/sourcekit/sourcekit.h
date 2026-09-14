// The stable public SourceKit C ABI used by this tool. Xcode ships the library
// without its headers; these declarations mirror the official header:
// https://github.com/swiftlang/swift/blob/main/tools/SourceKit/tools/sourcekitd/include/sourcekitd/sourcekitd.h
// No parser, resolver, or other compiler implementation is included here.
#ifndef LEMMASWIFT_SOURCEKIT_H
#define LEMMASWIFT_SOURCEKIT_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct sourcekitd_uid_s *sourcekitd_uid_t;
typedef void *sourcekitd_object_t;
typedef void *sourcekitd_response_t;
typedef struct { uint64_t data[3]; } sourcekitd_variant_t;

void sourcekitd_initialize(void);
sourcekitd_uid_t sourcekitd_uid_get_from_cstr(const char *string);
sourcekitd_object_t sourcekitd_request_dictionary_create(
  const sourcekitd_uid_t *keys, const sourcekitd_object_t *values, size_t count);
void sourcekitd_request_dictionary_set_string(
  sourcekitd_object_t dict, sourcekitd_uid_t key, const char *string);
void sourcekitd_request_dictionary_set_int64(
  sourcekitd_object_t dict, sourcekitd_uid_t key, int64_t value);
void sourcekitd_request_dictionary_set_uid(
  sourcekitd_object_t dict, sourcekitd_uid_t key, sourcekitd_uid_t value);
void sourcekitd_request_dictionary_set_value(
  sourcekitd_object_t dict, sourcekitd_uid_t key, sourcekitd_object_t value);
sourcekitd_object_t sourcekitd_request_array_create(const sourcekitd_object_t *objects, size_t count);
void sourcekitd_request_array_set_string(sourcekitd_object_t array, size_t index, const char *string);
void sourcekitd_request_release(sourcekitd_object_t object);
sourcekitd_response_t sourcekitd_send_request_sync(sourcekitd_object_t request);
bool sourcekitd_response_is_error(sourcekitd_response_t response);
const char *sourcekitd_response_error_get_description(sourcekitd_response_t response);
sourcekitd_variant_t sourcekitd_response_get_value(sourcekitd_response_t response);
char *sourcekitd_variant_json_description_copy(sourcekitd_variant_t variant);
void sourcekitd_response_dispose(sourcekitd_response_t response);
#endif
