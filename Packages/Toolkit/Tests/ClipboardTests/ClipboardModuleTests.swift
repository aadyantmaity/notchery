import Core
import Testing
@testable import Clipboard

@Test func toolIDsAreUnique() {
    let ids = ClipboardModule.tools.map(\.id)
    #expect(Set(ids).count == ids.count)
}
