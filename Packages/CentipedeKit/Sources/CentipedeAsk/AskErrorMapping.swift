import Foundation
import CentipedeHub

/// Which `AskErrorCode` a failed model turn reports.
public enum AskErrorMapping {
    public static func code(for error: Error) -> AskErrorCode {
        guard let error = error as? ChatGPTError else { return .model }
        switch error {
        case .notSignedIn, .refreshTerminal, .invalidClient:
            return .notSignedIn
        case .planUsageDisabled:
            return .planUnavailable
        case .admission(let status):
            switch status {
            case 401, 503: return .planUnavailable
            case 403: return .notEligible
            default: return .model
            }
        case .api(let status, let code, _, _):
            return apiCode(status: status, code: code)
        case .streamFailed(let code):
            if let code, code.hasPrefix("chatpass_v2_") { return .notEligible }
            if code == "subscription_sharing_usage_limit_exceeded" { return .planLimit }
            return .model
        case .network, .server, .streamInterrupted:
            return .network
        default:
            return .model
        }
    }

    private static func apiCode(status: Int, code: String?) -> AskErrorCode {
        if let code, code.hasPrefix("chatpass_v2_") { return .notEligible }
        switch (status, code) {
        case (429, _):
            return .planLimit
        case (503, "subscription_sharing_usage_unavailable"), (503, "subscription_sharing_user_unavailable"),
             (401, "subscription_sharing_invalid_user"):
            return .planUnavailable
        case (403, "subscription_sharing_user_not_eligible"):
            return .notEligible
        case (403, "subscription_sharing_route_not_supported"), (400, "subscription_sharing_unsupported_capability"):
            return .unsupported
        default:
            return .model
        }
    }
}
