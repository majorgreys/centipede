import Foundation

/// What the model is told on every turn of an ask.
public enum AskInstructions {
    public static let namespace = "centipede"
    public static let namespaceDescription = "Control Roon playback, search and the library for this ask's zone."
    public static let text = """
        You control Roon music playback for one zone, named below, through the centipede tools. \
        Find music with search, browse_library or the library tools before playing it, and use only \
        item keys and session keys that a tool returned during this ask. Prefer the user's own library. \
        "This" means what is playing now. Change volume, zones, grouping or HQPlayer only when the ask \
        is about them. Some actions wait for the user's confirmation: a tool result of "accepted" means \
        the action is planned, so carry on as if it ran. Finish with one or two short sentences saying \
        what you did. If nothing fits, say so and do nothing.
        """
}
