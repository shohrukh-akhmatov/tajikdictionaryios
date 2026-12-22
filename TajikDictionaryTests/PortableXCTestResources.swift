import Foundation
import XCTest

private final class PortableXCTestBundleMarker: NSObject {}

enum PortableXCTestResources {
    static func vector(_ name: String, ext: String) throws -> URL {
        try XCTUnwrap(
            Bundle(for: PortableXCTestBundleMarker.self).url(forResource: name, withExtension: ext),
            "Missing XCTest resource: \(name).\(ext)"
        )
    }

    static func app(_ name: String, ext: String, subdirectory: String? = nil) throws -> URL {
        let bundle = Bundle.main
        let nested = subdirectory.flatMap { bundle.url(forResource: name, withExtension: ext, subdirectory: $0) }
        return try XCTUnwrap(
            nested ?? bundle.url(forResource: name, withExtension: ext),
            "Missing app resource: \(name).\(ext)"
        )
    }
}
