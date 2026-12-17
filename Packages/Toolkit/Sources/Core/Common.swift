import Foundation
import SwiftUI

// Small parts that more than one module uses.

/// An error, in words for the user of the tool.
public struct Problem: Error, Equatable, LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }

    /// Simple text for the usual errors of a file write. All other errors stay the same.
    public static func saving(_ error: any Error) -> any Error {
        let chain = sequence(first: error as NSError) { $0.userInfo[NSUnderlyingErrorKey] as? NSError }
        for error in chain {
            switch (error.domain, error.code) {
            // The original is not readable. The folder is not the cause.
            case (NSCocoaErrorDomain, CocoaError.fileReadNoPermission.rawValue): return error
            case (NSPOSIXErrorDomain, Int(EPERM)):
                return Problem("macOS does not let Notchery save in this folder. Allow it in Settings, under Permissions.")
            case (NSPOSIXErrorDomain, Int(EACCES)), (NSPOSIXErrorDomain, Int(EROFS)),
                 (NSCocoaErrorDomain, CocoaError.fileWriteNoPermission.rawValue), (NSCocoaErrorDomain, CocoaError.fileWriteVolumeReadOnly.rawValue):
                return Problem("This folder is read-only. Move the original to another folder.")
            case (NSPOSIXErrorDomain, Int(ENOSPC)), (NSCocoaErrorDomain, CocoaError.fileWriteOutOfSpace.rawValue):
                return Problem("The disk is full. Free some space, then try again.")
            default: continue
            }
        }
        return error
    }
}

/// "1 key", "1,200 keys".
public func counted(_ count: Int, _ one: String, _ many: String? = nil) -> String {
    "\(count.formatted(.number.locale(Locale(identifier: "en_US")))) \(count == 1 ? one : many ?? one + "s")"
}

public enum CSV {
    /// Adds quotes to a field when RFC 4180 makes them necessary. It also adds them to keep spaces at the two ends.
    public static func field(_ text: String) -> String {
        let bytes = text.utf8
        let needsQuotes = bytes.contains { $0 == 0x22 || $0 == 0x2C || $0 == 0x0A || $0 == 0x0D }
            || bytes.first == 0x20 || bytes.last == 0x20 || bytes.first == 0x09 || bytes.last == 0x09
        // The literal option finds a quote that has a combining mark after it.
        return needsQuotes ? "\"" + text.replacingOccurrences(of: "\"", with: "\"\"", options: .literal) + "\"" : text
    }

    /// Programs ignore an empty line. Thus a row with only an empty cell gets quotes.
    public static func row(_ cells: [String]) -> String { cells == [""] ? "\"\"" : cells.joined(separator: ",") }
}

extension ToolInput {
    /// The text without spaces at the ends. Nil if it is empty or longer than `limit` bytes.
    /// This examines no text after the limit. Thus a very large clipboard uses almost no time.
    public func trimmedText(limit: Int) -> String? {
        guard let text, text.utf8.prefix(limit + 1).count <= limit else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// One line for text input.
public struct LineField: View {
    private let label: String
    private let prompt: String
    @Binding private var text: String

    public init(_ label: String, prompt: String, text: Binding<String>) {
        self.label = label
        self.prompt = prompt
        _text = text
    }

    public var body: some View {
        TextField(label, text: $text, prompt: Text(prompt).foregroundStyle(Style.textSecondary))
            .textFieldStyle(.plain)
            .autocorrectionDisabled()
            .font(Style.code)
            .foregroundStyle(Style.textPrimary)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .fieldBox()
    }
}

public struct Checkbox: View {
    private let title: String
    @Binding private var isOn: Bool

    public init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        _isOn = isOn
    }

    public var body: some View {
        Toggle(title, isOn: $isOn).toggleStyle(.checkbox).font(Style.caption).foregroundStyle(Style.textPrimary).fixedSize()
    }
}
