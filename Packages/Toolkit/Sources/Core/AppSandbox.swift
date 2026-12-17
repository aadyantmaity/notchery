import Foundation

/// The App Store version runs in the sandbox of macOS. There, an app can use only the folders and files that the user
/// selected, and Downloads, Movies and Music.
public enum AppSandbox {
    /// macOS sets this value when it starts an app in the sandbox.
    public static let isOn = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
}
