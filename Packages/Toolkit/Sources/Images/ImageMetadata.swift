import Foundation
import ImageIO

/// EXIF, XMP and IPTC. ImageIO reads them into one list of tags. It writes them again where the new format permits
/// it.
enum ImageMetadata {
    /// Tags that describe the pixels of the old file. They would be incorrect in the new file.
    private static let structural: Set<String> = [
        "tiff:Orientation", "tiff:ImageWidth", "tiff:ImageLength", "tiff:TileWidth", "tiff:TileLength", "tiff:Compression",
        "tiff:PhotometricInterpretation", "tiff:BitsPerSample", "tiff:SamplesPerPixel", "tiff:PlanarConfiguration",
        "exif:PixelXDimension", "exif:PixelYDimension", "exif:ColorSpace", "exif:ComponentsConfiguration",
        "exif:CompressedBitsPerPixel",
    ]

    private static let locationTags: Set<String> = [
        "photoshop:City", "photoshop:State", "photoshop:Country",
        "Iptc4xmpCore:Location", "Iptc4xmpCore:CountryCode", "Iptc4xmpCore:CreatorContactInfo",
        "Iptc4xmpExt:LocationCreated", "Iptc4xmpExt:LocationShown", "dc:coverage", "xmpDM:shotLocation",
        // IPTC fields without an XMP name: content location code and name, city, sublocation, state and country.
        "Iptc4xmpCore:IIM2-026", "Iptc4xmpCore:IIM2-027", "Iptc4xmpCore:IIM2-090", "Iptc4xmpCore:IIM2-092",
        "Iptc4xmpCore:IIM2-095", "Iptc4xmpCore:IIM2-100", "Iptc4xmpCore:IIM2-101",
    ]

    /// When the user removes the location, only known groups of tags stay. Drones, phones and apps put coordinates
    /// in their own groups, and a full list of these is not possible.
    private static let keptNamespaces: Set<String> = [
        "http://ns.adobe.com/exif/1.0/", "http://cipa.jp/exif/1.0/", "http://ns.adobe.com/exif/1.0/aux/",
        "http://ns.adobe.com/tiff/1.0/", "http://purl.org/dc/elements/1.1/", "http://ns.adobe.com/xap/1.0/",
        "http://ns.adobe.com/xap/1.0/rights/", "http://ns.adobe.com/photoshop/1.0/",
        "http://iptc.org/std/Iptc4xmpCore/1.0/xmlns/",
    ]

    /// Free fields that cameras and apps fill with their own data. This data can contain coordinates.
    private static let unpredictable: Set<String> = ["exif:UserComment", "exif:MakerNote", "photoshop:History", "xmp:Thumbnails"]

    static func isLocation(_ path: String) -> Bool {
        if locationTags.contains(path) { return true }
        let path = path.lowercased()
        // DJI drones use the spelling "Longtitude".
        return path.hasPrefix("geo:") || ["gps", "latitude", "longitude", "longtitude", "altitude", "geotag"].contains { path.contains($0) }
    }

    private static func tags(_ metadata: CGImageMetadata) -> [(path: String, tag: CGImageMetadataTag)] {
        (CGImageMetadataCopyTags(metadata) as? [CGImageMetadataTag] ?? []).compactMap { tag in
            guard let name = CGImageMetadataTagCopyName(tag) as String? else { return nil }
            return ("\(CGImageMetadataTagCopyPrefix(tag) as String? ?? ""):\(name)", tag)
        }
    }

    static func hasLocation(_ metadata: CGImageMetadata) -> Bool {
        tags(metadata).contains { isLocation($0.path) }
    }

    /// The tags for the new file. The new file is always upright.
    static func prepared(_ source: CGImageMetadata?, removingLocation: Bool) -> CGImageMetadata {
        let result: CGMutableImageMetadata
        if removingLocation {
            result = CGImageMetadataCreateMutable()
            for (path, tag) in source.map(tags) ?? [] {
                guard let namespace = CGImageMetadataTagCopyNamespace(tag) as String?, keptNamespaces.contains(namespace),
                      !structural.contains(path), !unpredictable.contains(path), !isLocation(path), !path.contains(":IIM")
                else { continue }
                if let prefix = CGImageMetadataTagCopyPrefix(tag) {
                    CGImageMetadataRegisterNamespaceForPrefix(result, namespace as CFString, prefix, nil)
                }
                CGImageMetadataSetTagWithPath(result, nil, path as CFString, tag)
            }
        } else {
            result = source.flatMap(CGImageMetadataCreateMutableCopy) ?? CGImageMetadataCreateMutable()
            for path in structural { CGImageMetadataRemoveTagWithPath(result, nil, path as CFString) }
        }
        CGImageMetadataSetValueWithPath(result, nil, "tiff:Orientation" as CFString, "1" as CFString)
        return result
    }

    /// EXIF and XMP as blocks of bytes for WebP, because ImageIO cannot write WebP.
    static func blocks(_ metadata: CGImageMetadata) -> (exif: Data?, xmp: Data?) {
        (exifBlock(metadata), CGImageMetadataCreateXMPData(metadata, nil) as Data?)
    }

    /// ImageIO makes EXIF only as part of a file. Thus this writes a JPG of one pixel and gets the EXIF from it.
    private static func exifBlock(_ metadata: CGImageMetadata) -> Data? {
        let file = NSMutableData()
        guard let pixel = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)?.makeImage(),
              let destination = CGImageDestinationCreateWithData(file, ImageFormat.jpg.type.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImageAndMetadata(destination, pixel, metadata, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        let bytes = [UInt8](file as Data)
        var offset = 2
        while offset + 4 <= bytes.count, bytes[offset] == 0xFF, bytes[offset + 1] != 0xDA {
            let end = offset + 2 + Int(bytes[offset + 2]) << 8 + Int(bytes[offset + 3])
            guard end <= bytes.count else { return nil }
            if bytes[offset + 1] == 0xE1, bytes[(offset + 4)..<end].starts(with: "Exif\0\0".utf8) {
                return Data(bytes[(offset + 10)..<end])
            }
            offset = end
        }
        return nil
    }
}
