import SwiftUI

/// "Check for Updates…" as the popover's gear menu shows it. Set in the
/// environment by `DropdownView`; nil hides the item.
struct UpdateCheckAction {
    var enabled: Bool
    var perform: () -> Void
}

extension EnvironmentValues {
    @Entry var updateCheck: UpdateCheckAction? = nil
}
