import CSourceKit
import Foundation

enum SourceKitRequest {
  // Swift initializes static stored properties exactly once, including with
  // concurrent callers. SourceKit owns the service for the process lifetime.
  private static let initialized: Void = sourcekitd_initialize()

  static func send(
    _ request: String,
    strings: [String: String] = [:],
    integers: [String: Int] = [:],
    arrays: [String: [String]] = [:]
  ) throws -> [String: Any] {
    _ = initialized
    guard let object = sourcekitd_request_dictionary_create(nil, nil, 0) else {
      throw SwiftCompilerError("SourceKit could not allocate a request")
    }
    defer { sourcekitd_request_release(object) }
    sourcekitd_request_dictionary_set_uid(object, uid("key.request"), uid(request))
    for (key, value) in strings {
      sourcekitd_request_dictionary_set_string(object, uid(key), value)
    }
    for (key, value) in integers {
      sourcekitd_request_dictionary_set_int64(object, uid(key), Int64(value))
    }
    for (key, values) in arrays {
      guard let array = sourcekitd_request_array_create(nil, 0) else {
        throw SwiftCompilerError("SourceKit could not allocate request arguments")
      }
      for value in values {
        // SOURCEKITD_ARRAY_APPEND is size_t(-1); setting index zero on an empty
        // XPC-backed SourceKit array is API misuse rather than an append.
        sourcekitd_request_array_set_string(array, -1, value)
      }
      sourcekitd_request_dictionary_set_value(object, uid(key), array)
      sourcekitd_request_release(array)
    }
    guard let response = sourcekitd_send_request_sync(object) else {
      throw SwiftCompilerError("SourceKit returned no response")
    }
    defer { sourcekitd_response_dispose(response) }
    if sourcekitd_response_is_error(response) {
      let reason = sourcekitd_response_error_get_description(response).map(String.init(cString:))
      throw SwiftCompilerError(reason ?? "SourceKit request failed")
    }
    guard let json = sourcekitd_variant_json_description_copy(sourcekitd_response_get_value(response)) else {
      throw SwiftCompilerError("SourceKit returned no response value")
    }
    defer { free(json) }
    let data = Data(bytes: json, count: strlen(json))
    guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw SwiftCompilerError("SourceKit returned a non-dictionary response")
    }
    return result
  }

  private static func uid(_ string: String) -> sourcekitd_uid_t? {
    sourcekitd_uid_get_from_cstr(string)
  }
}
