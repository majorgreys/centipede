import Foundation
import CentipedeCore
import OpenAIResponses

/// Turns a non-2xx Responses/models reply into a `ChatGPTError`. The body is
/// parsed for its structured fields only; it is never logged or kept.
enum OpenAIErrorMapping {
    static func map(status: Int, body: Data, requestId: String?) -> ChatGPTError {
        let json = try? JSONDecoder().decode(JSONValue.self, from: body)
        if let error = json?["error"], case .object = error {
            return .api(status: status, code: error["code"]?.stringValue,
                        param: error["param"]?.stringValue, requestId: requestId)
        }
        if [401, 403, 503].contains(status) {
            if json == nil || json?["detail"] != nil { return .admission(status) }
        }
        return .api(status: status, code: nil, param: nil, requestId: requestId)
    }
}
