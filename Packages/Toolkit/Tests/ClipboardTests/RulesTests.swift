import Core
import Foundation
import Testing
@testable import Clipboard

private func item(_ text: String, age: TimeInterval = 0, bytes: Int = 10, pinned: Bool = false, types: [String] = []) -> ClipboardItem {
    ClipboardItem(kind: .text, text: text, byteCount: bytes, digest: text, types: types, copiedAt: now - age, isPinned: pinned)
}
private let now = Date(timeIntervalSince1970: 1_800_000_000)

@Suite struct RulesTests {
    private func kept(_ items: [ClipboardItem], _ settings: HistorySettings) -> [String] {
        let removed = HistoryRules.expired(items, settings: settings, now: now)
        return items.filter { !removed.contains($0.id) }.map(\.text)
    }

    @Test func countLimitKeepsTheNewestAndDoesNotCountPins() {
        let items = [item("a", age: 1), item("pin", age: 2, pinned: true), item("b", age: 3), item("c", age: 4), item("old pin", age: 5, pinned: true)]
        #expect(kept(items, HistorySettings(maximumCount: 2)) == ["a", "pin", "b", "old pin"])
    }

    @Test func ageLimit() {
        let items = [item("new", age: 3_600), item("old", age: 2 * 86_400), item("pin", age: 900 * 86_400, pinned: true)]
        #expect(kept(items, HistorySettings(maximumDays: 1)) == ["new", "pin"])
        #expect(kept(items, HistorySettings(maximumDays: nil)) == ["new", "old", "pin"])
    }

    @Test func totalSizeLimit() {
        let third = HistoryRules.maximumTotalBytes / 3
        let items = [item("a", bytes: third), item("b", bytes: third), item("c", bytes: third), item("d", bytes: third), item("small")]
        #expect(kept(items, HistorySettings()) == ["a", "b", "c"] || kept(items, HistorySettings()) == ["a", "b", "c", "small"])
        #expect(!HistoryRules.canPin(item("big", bytes: third * 2), in: [item("p", bytes: third * 2, pinned: true)]))
    }

    @Test(arguments: Pasteboard.privateTypes) func privateItemsAreAlwaysRemovedEvenPinned(type: String) {
        #expect(kept([item("secret", pinned: true, types: ["public.utf8-plain-text", type]), item("fine")], HistorySettings()) == ["fine"])
    }

    @Test(arguments: ["https://example.com/a?b=c", "HTTP://EXAMPLE.com", " https://example.com\n", "mailto:a@example.com"])
    func links(text: String) { #expect(HistoryRules.isLink(text)) }

    @Test(arguments: ["see https://example.com", "example.com", "https://", "javascript:alert(1)", "note: hi", "a:b", ""])
    func notLinks(text: String) { #expect(!HistoryRules.isLink(text)) }

    @Test func titles() {
        #expect(item("\n\n   hello   there \nmore").title == "hello there")
        #expect(item(" \n\t").title == "Blank text")
        var files = item("")
        files.kind = .files
        files.paths = ["/a/One.txt", "/a/Two.txt", "/a/Three.txt"]
        #expect(files.title == "One.txt and 2 more")
    }

    @Test func searchNeedsEveryWordInAnyOrderIgnoringCaseAndAccents() {
        #expect(HistoryRules.matches("Crème brûlée recipe", words: HistoryRules.words("RECIPE  creme")))
        #expect(!HistoryRules.matches("Crème brûlée recipe", words: ["creme", "soup"]))
    }

    @Test func appThatJustLeftStillCounts() {
        let vault = SourceApp(bundleID: "v", name: "Vault"), notes = SourceApp(bundleID: "n", name: "Notes")
        var front = FrontApps(current: vault)
        front.activate(notes, at: now)
        #expect(front.recent(at: now + 2) == [notes, vault])
        #expect(front.recent(at: now + 10) == [notes])
        front.activate(nil, at: now + 10)
        #expect(front.recent(at: now + 11) == [notes])
    }

    @Test func exclusionIgnoresCase() {
        #expect(HistorySettings().excludes([SourceApp(bundleID: "COM.APPLE.PASSWORDS", name: "")]))
        #expect(!HistorySettings().excludes([SourceApp(bundleID: "com.apple.Notes", name: "")]))
    }

    @Test func ages() {
        #expect(age(of: now - 30, at: now) == "just now")
        #expect(age(of: now - 120, at: now) == "2 min ago")
        #expect(age(of: now - 7_200, at: now) == "2 h ago")
        #expect(age(of: now - 86_400, at: now) == "1 day ago")
    }

    @Test func listFilters() {
        let a = item("a"), b = item("b", pinned: true)
        #expect(HistoryView.visible([a, b], found: nil, pinnedOnly: false) == [a, b])
        #expect(HistoryView.visible([a, b], found: nil, pinnedOnly: true) == [b])
        #expect(HistoryView.visible([a, b], found: [a.id], pinnedOnly: true) == [])
    }
}
