import Core
import Testing
@testable import Images

@Test func toolIDsAreUnique() {
    let ids = ImagesModule.tools.map(\.id)
    #expect(Set(ids).count == ids.count)
}

@Test func thereAreFourTools() {
    #expect(ImagesModule.tools.map(\.name) == ["Image converter", "Resize images", "Crop image", "Compress images"])
}
