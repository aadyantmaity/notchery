import AppKit
import Core
import Foundation
import Testing
@testable import Images

private func doc(_ body: String) -> Data { Sample.svg(body, size: "width='400' height='300' viewBox='0 0 400 300'") }

/// Usual files from drawing programs. The app must accept them and draw them.
@Suite struct DrawingProgramSVGTests {
    /// Inkscape and Sketch write the region as a multiple of the shape. A blurred thin line gets a large number.
    @Test(arguments: ["y='-6' height='13'", "y='-1200%' height='2500%'"]) func blurredThinLine(_ region: String) {
        let data = doc("<defs><filter id='f' x='-0.03' width='1.06' \(region)><feGaussianBlur stdDeviation='5'/></filter></defs><rect x='20' y='149' width='360' height='2' fill='#f00' style='filter:url(#f)'/>")
        #expect(throws: Never.self) { try SVGFile(data: data) }
    }

    /// Plotly writes an opacity on each point. D3 uses a class.
    @Test(arguments: [("", "style='opacity: 0.7; stroke-width: 0px;'"), ("<style>.dot{opacity:.6}</style>", "class='dot'"), ("<style>.dot{opacity:1 !important}</style>", "class='dot'")])
    func scatterPlot(_ style: String, _ attributes: String) {
        let data = doc(style + (0..<6_000).map { "<circle \(attributes) cx='\($0 * 7 % 400)' cy='\($0 * 13 % 300)' r='3' fill='#1f77b4'/>" }.joined())
        #expect(throws: Never.self) { try SVGFile(data: data) }
    }

    /// Figma gives each Material icon its own mask.
    @Test func sheetWith520Icons() {
        let data = doc((0..<520).map { i in
            let (x, y) = (i % 25 * 16, i / 25 * 14)
            return "<mask id='m\(i)' style='mask-type:alpha' maskUnits='userSpaceOnUse' x='\(x)' y='\(y)' width='16' height='14'><rect x='\(x)' y='\(y)' width='16' height='14' fill='#D9D9D9'/></mask><g mask='url(#m\(i))'><circle cx='\(x + 8)' cy='\(y + 7)' r='6'/></g>"
        }.joined())
        #expect(throws: Never.self) { try SVGFile(data: data) }
    }

    /// The rule is only for shapes in the group. But the check also applies it to the shapes in the mask itself.
    @Test(arguments: [
        "<style>.photo rect{mask:url(#m)}</style><mask id='m'><rect width='400' height='200' fill='#fff'/></mask><g class='photo'><rect width='400' height='300' fill='#f00'/></g>",
        "<style>g.a path{clip-path:url(#c)}</style><clipPath id='c'><path d='M0 0h400v200H0z'/></clipPath><g class='a'><path d='M0 0h400v300H0z' fill='#f00'/></g>",
    ]) func ruleThatLooksLikeACircle(_ body: String) {
        #expect(throws: Never.self) { try SVGFile(data: doc(body)) }
    }

    /// AppKit does not draw the contents of `a` and `switch`. The tool saves an empty picture and does not tell the user.
    @Test(arguments: ["<a href='https://example.com'><rect width='400' height='300' fill='#f00'/></a>", "<switch><g><rect width='400' height='300' fill='#f00'/></g></switch>"])
    func linksAndSwitchesAreDrawn(_ body: String) async throws {
        let scratch = try Scratch()
        let outcome = try await run(scratch.file("a.svg", doc(body)), .convert(.png))
        #expect(isClose(try Opened(#require(outcome.file)).color(0.5, 0.5), RGBA(1, 0, 0, 1)), "\(outcome.notes)")
    }

    /// Maps and traced drawings have many outlines. The estimate of the time must not refuse them.
    @Test func aMapWithManyPaths() throws {
        let paths = (0..<20_000).map { "<path d='M\($0 * 7 % 390) \($0 * 13 % 290)l4 1 2 4-5 2z' fill='#\($0 % 9)7a'/>" }.joined()
        let file = try SVGFile(data: doc(paths))
        _ = try file.draw(file.size(longestSide: 4_000))
    }

    /// The check accepts this file, but one filter needs more than 2.5 GB.
    @Test func largeFilterRegionIsRefused() async {
        await #expect(processExitsWith: .success) {
            Thread.detachNewThread {
                while true {
                    usleep(5_000)
                    var info = rusage_info_v4()
                    _ = withUnsafeMutablePointer(to: &info) {
                        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
                    }
                    if info.ri_phys_footprint > 2_500 << 20 { _exit(9) }
                }
            }
            let data = doc("<filter id='m' filterUnits='userSpaceOnUse' x='-19000' y='-19000' width='20000' height='20000'><feGaussianBlur stdDeviation='5'/></filter><rect filter='url(#m)' width='400' height='300' fill='#f00'/>")
            if let file = try? SVGFile(data: data) { _ = try? file.draw(file.defaultSize) }
        }
    }
}
