import Foundation
import XCTest
@testable import ThumbnailGridStudio

final class ExportPathResolverTests: XCTestCase {
    func testContactSheetIsSavedBesideVideoWithSelectedExtension() {
        let videoURL = URL(fileURLWithPath: "/Users/test/Movies/Season 1/Episode 01.mkv")

        let jpgURL = ExportPathResolver.contactSheetURL(for: videoURL, format: .jpg)
        let pngURL = ExportPathResolver.contactSheetURL(for: videoURL, format: .png)

        XCTAssertEqual(jpgURL.path, "/Users/test/Movies/Season 1/Episode 01.jpg")
        XCTAssertEqual(pngURL.path, "/Users/test/Movies/Season 1/Episode 01.png")
    }

    func testSeparateThumbnailsFolderIsBesideVideo() {
        let videoURL = URL(fileURLWithPath: "/Users/test/Movies/Season 1/Episode 01.mp4")

        let folderURL = ExportPathResolver.separateThumbnailsDirectory(for: videoURL)

        XCTAssertEqual(folderURL.path, "/Users/test/Movies/Season 1/Episode 01")
    }
}
