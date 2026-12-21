import Foundation

/// Which model to use when the user has not chosen one. A rule, not a name,
/// so it survives OpenAI renaming models.
public enum ChatGPTModelDefault {
    /// The first listed model whose slug contains "luna" (the route lists
    /// newest first, so that is the newest Luna); otherwise the last listed
    /// model (the smallest); nil for an empty list.
    public static func pick(_ models: [ChatGPTModel]) -> ChatGPTModel? {
        models.first { $0.slug.range(of: "luna", options: .caseInsensitive) != nil } ?? models.last
    }
}
