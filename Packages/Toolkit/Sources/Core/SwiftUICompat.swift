import SwiftUI

/// Use `@ViewState` in all places where you would write `@State`.
///
/// In the macOS 27 SDK, `@State` is a macro, and only Xcode includes its plugin. Thus `@State` does not compile with
/// Command Line Tools. This alias refers to the same property wrapper directly.
public typealias ViewState = SwiftUI.State
