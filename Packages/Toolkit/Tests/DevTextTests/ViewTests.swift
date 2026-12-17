import AppKit
import Core
import SwiftUI
import Testing
@testable import DevText

/// Does the layout of tools in a window that never shows. It measures size and time, not appearance.
@MainActor private func height(_ view: AnyView, wait: Duration = .milliseconds(150)) async throws -> CGFloat {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 376, height: 600), styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: view.frame(width: 376).fixedSize(horizontal: false, vertical: true))
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: wait)
    host.layoutSubtreeIfNeeded()
    #expect(host.fittingSize.width <= 376, "\(host.fittingSize)")
    return host.fittingSize.height
}

@MainActor @Test func everyToolFitsThePanel() async throws {
    for tool in DevTextModule.tools {
        for text in ["", "{\"a\": 1}", "a: 1\nb: [", "select a, b from t", String(repeating: "wide", count: 200)] {
            let height = try await height(tool.makeView(text.isEmpty ? .none : .text(text)))
            #expect(height > 60 && height < 420, "\(tool.id): \(height)")
        }
    }
}

@MainActor @Test func hugeTextDoesNotFreezeTheApp() async throws {
    let json = "[" + Array(repeating: #"{"id": 1, "name": "Ann"}"#, count: 200_000).joined(separator: ",\n") + "]"
    let clock = ContinuousClock()
    for tool in DevTextModule.tools {
        for text in [json, json + "x"] {
            let start = clock.now
            _ = try await height(tool.makeView(.text(text)), wait: .milliseconds(1))
            #expect(clock.now - start < .seconds(1), "\(tool.id) \(clock.now - start)")
        }
    }
}
