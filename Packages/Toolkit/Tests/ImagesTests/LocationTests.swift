import Core
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Images

/// Location data in all known places. Place names start with "Zz", thus the test can find them in the bytes.
private var located: [CFString: Any] { [
    kCGImagePropertyGPSDictionary: [
        kCGImagePropertyGPSLatitude: 48.5, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 2.25,
        kCGImagePropertyGPSLongitudeRef: "E", kCGImagePropertyGPSAltitude: 33.0, kCGImagePropertyGPSDateStamp: "2024:01:02",
        kCGImagePropertyGPSAreaInformation: "ZzArea", kCGImagePropertyGPSProcessingMethod: "ZzMethod",
    ] as [CFString: Any],
    kCGImagePropertyIPTCDictionary: [
        kCGImagePropertyIPTCCity: "ZzCity", kCGImagePropertyIPTCSubLocation: "ZzSub", kCGImagePropertyIPTCProvinceState: "ZzState",
        kCGImagePropertyIPTCCountryPrimaryLocationName: "ZzCountry", kCGImagePropertyIPTCCountryPrimaryLocationCode: "ZZZ",
        kCGImagePropertyIPTCContentLocationName: "ZzContent", kCGImagePropertyIPTCContentLocationCode: "ZzCode",
        kCGImagePropertyIPTCCaptionAbstract: "A caption",
    ] as [CFString: Any],
    kCGImagePropertyExifDictionary: [
        kCGImagePropertyExifDateTimeOriginal: "2024:01:02 03:04:05", kCGImagePropertyExifUserComment: "ZzComment",
    ] as [CFString: Any],
    kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Maker", kCGImagePropertyTIFFModel: "Model 1"] as [CFString: Any],
] }

/// The same data, and XMP that only some cameras and apps write.
private func metadata() throws -> CGImageMetadata {
    let plain = try Opened(Sample.data([Sample.quarters()], .jpeg, properties: located))
    let result = try #require(plain.metadata.flatMap(CGImageMetadataCreateMutableCopy))
    let groups = [("drone-dji", "http://www.dji.com/drone-dji/1.0/", ["GpsLatitude", "GpsLongtitude", "AbsoluteAltitude", "FlightNote"]),
                  ("Iptc4xmpExt", "http://iptc.org/std/Iptc4xmpExt/2008-02-29/", ["LocationCreated", "LocationShown"]),
                  ("geo", "http://www.w3.org/2003/01/geo/wgs84_pos#", ["lat", "long"]),
                  ("madeup", "http://example.com/whatever/", ["where"])]
    for (prefix, namespace, names) in groups {
        _ = CGImageMetadataRegisterNamespaceForPrefix(result, namespace as CFString, prefix as CFString, nil)
        for name in names { #expect(CGImageMetadataSetValueWithPath(result, nil, "\(prefix):\(name)" as CFString, "Zz\(name)" as CFString)) }
    }
    return result
}

private let sources: [UTType] = [.jpeg, .png, .heic, .tiff, .webP]

@Test(arguments: sources, ImageFormat.allCases)
func locationIsRemovedEverywhere(type: UTType, format: ImageFormat) async throws {
    let scratch = try Scratch()
    let file = try scratch.file("a.x", Sample.data([Sample.quarters()], type, metadata: metadata()))
    let before = try Opened(file)
    #expect(before.properties[kCGImagePropertyGPSDictionary] != nil)
    #expect(before.bytes.contains("ZzCity") && before.bytes.contains("ZzGpsLatitude") && before.bytes.contains("Zzwhere"))
    #expect(try ImageInfo.read(file).hasLocation)

    // This includes the same format, where there is no other change.
    let outcome = try await run(file, .convert(format), removingLocation: true)
    #expect(outcome.notes == ["Location removed"])
    let after = try Opened(#require(outcome.file))
    #expect(after.properties[kCGImagePropertyGPSDictionary] == nil)
    #expect(after.tags.keys.filter { ImageMetadata.isLocation($0) } == [])
    #expect(after.tags.filter { $0.value.contains("Zz") || $0.value.contains("ZZZ") } == [:])
    for text in ["Zz", "ZZZ", "GPS", "Gps", "48,30"] { #expect(!after.bytes.contains(text), "\(text)") }
    #expect(exifTags(after.bytes)?.contains(0x8825) != true)
    #expect(try !ImageInfo.read(#require(outcome.file)).hasLocation)
    // The other tags stay.
    #expect(after.tags["tiff:Make"] == "Maker")
    #expect(after.tags["photoshop:DateCreated"] != nil || after.tags["exif:DateTimeOriginal"] != nil)
    #expect(after.tags.values.contains("A caption"))
}

@Test(arguments: sources, ImageFormat.allCases)
func locationIsKeptOtherwise(type: UTType, format: ImageFormat) async throws {
    guard type != format.type else { return }
    let scratch = try Scratch()
    let file = try scratch.file("a.x", Sample.data([Sample.quarters()], type, metadata: metadata()))
    let outcome = try await run(file, .convert(format))
    #expect(outcome.notes == [])
    let after = try Opened(#require(outcome.file))
    let gps = try #require(after.properties[kCGImagePropertyGPSDictionary] as? [CFString: Any])
    #expect(gps[kCGImagePropertyGPSLatitude] as? Double == 48.5)
    #expect(gps[kCGImagePropertyGPSLongitude] as? Double == 2.25)
    #expect(after.tags["photoshop:City"] == "ZzCity")
    #expect(after.tags["drone-dji:GpsLatitude"] == "ZzGpsLatitude", "\(after.tags.keys.sorted())")
    #expect(after.tags["tiff:Make"] == "Maker")
}

@Test func theOtherToolsRemoveLocationToo() async throws {
    let scratch = try Scratch()
    let data = try Sample.data([Sample.noise(200, 100)], .jpeg, properties: [kCGImageDestinationLossyCompressionQuality: 1.0], metadata: metadata())
    let file = try scratch.file("a.jpg", data)
    for action in [ImageRecipe.Action.compress(.smaller), .resize(Resizing(size: .percent(50))), .resize(Resizing())] {
        let made = try await result(file, action, removingLocation: true)
        for text in ["ZzCity", "ZzGps", "ZzSub", "Zzwhere"] { #expect(!made.bytes.contains(text), "\(text)") }
        #expect(made.properties[kCGImagePropertyGPSDictionary] == nil)
        // The sizes from the camera are incorrect now.
        #expect(made.tags["exif:PixelXDimension"].map { $0 == "\(made.size.width)" } ?? true)
    }
    for type in [UTType.jpeg, .heic, .webP] {
        let file = try scratch.file("c.x", Sample.data([Sample.noise(200, 100)], type, properties: [kCGImageDestinationLossyCompressionQuality: 1.0], metadata: metadata()))
        for action in [ImageRecipe.Action.compress(.smaller), .resize(Resizing(size: .percent(50)))] {
            let made = try await result(file, action)
            #expect(made.properties[kCGImagePropertyGPSDictionary] != nil && made.tags["drone-dji:GpsLatitude"] == "ZzGpsLatitude", "\(type) \(action)")
        }
    }

    let tight = try scratch.file("b.jpg", Sample.data([Sample.noise(120, 90)], .jpeg, properties: [kCGImageDestinationLossyCompressionQuality: 0.02], metadata: metadata()))
    #expect(try await run(tight, .compress(.better), removingLocation: true).reason
        == "The result was not smaller, so the original was kept, with its location.")
}

private extension Data {
    func contains(_ text: String) -> Bool { range(of: Data(text.utf8)) != nil }
}

/// The tags in the first directory of the first EXIF block. The test reads them directly. 0x8825 points to GPS.
private func exifTags(_ data: Data) -> Set<Int>? {
    let bytes = [UInt8](data)
    for start in bytes.indices.dropLast(12) {
        let isBig = bytes[start..<start + 4].elementsEqual([0x4D, 0x4D, 0, 42])
        guard isBig || bytes[start..<start + 4].elementsEqual([0x49, 0x49, 42, 0]) else { continue }
        func number(_ offset: Int, _ count: Int) -> Int {
            guard offset + count <= bytes.count else { return 0 }
            let part = bytes[offset..<offset + count]
            return (isBig ? Array(part) : part.reversed()).reduce(0) { $0 << 8 | Int($1) }
        }
        let directory = start + number(start + 4, 4)
        return Set((0..<number(directory, 2)).map { number(directory + 2 + $0 * 12, 2) })
    }
    return nil
}

@Test func theEXIFReaderInTheseTestsFindsGPS() throws {
    let data = try Sample.data([Sample.quarters()], .jpeg, metadata: metadata())
    #expect(exifTags(data)?.contains(0x8825) == true)
}
