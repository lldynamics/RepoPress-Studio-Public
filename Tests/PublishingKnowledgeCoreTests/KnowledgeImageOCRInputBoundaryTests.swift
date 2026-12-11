import CoreGraphics
import Foundation
import ImageIO
import XCTest

@testable import PublishingKnowledgeCore

final class KnowledgeImageOCRInputBoundaryTests: XCTestCase {
  func testOCRDisabledKeepsImageMetadataAndFilenameSearchFallback() throws {
    let imageData = try makePNG(width: 48, height: 32)
    let service = KnowledgeContentExtractionService { _, _ in
      XCTFail("Image extraction must not invoke the HTML extractor")
      return KnowledgeContentExtraction(
        kind: .webpage, title: "", authors: [], language: nil, summary: "", tags: [],
        sections: [], warnings: [])
    }

    let result = try service.extract(
      data: imageData,
      sourceName: "现场照片.png",
      fileExtension: "png",
      preferredKind: nil,
      options: KnowledgeImportOptions(performsImageOCR: false)
    )

    XCTAssertEqual(result.kind, .image)
    XCTAssertEqual(result.title, "现场照片")
    XCTAssertEqual(result.sections.map(\.text), ["现场照片"])
    XCTAssertNil(result.capturedText)
    XCTAssertEqual(
      result.imageMetadata,
      KnowledgeImageMetadata(
        imageTypeIdentifier: "public.png", pixelWidth: 48, pixelHeight: 32,
        frameCount: 1, recognizedRegionCount: 0)
    )
    XCTAssertTrue(result.warnings.contains("已关闭图片 OCR；图片仅以文件名可检索。"))
    XCTAssertTrue(result.warnings.contains("图片未识别到文字；已仅以文件名建立本机全文检索条目。"))
  }

  func testRejectsBytesThatAreNotAnImageContainer() {
    XCTAssertThrowsError(
      try KnowledgeImageOCRService().extract(
        data: Data("not an image".utf8), performsOCR: false)
    ) { error in
      guard case KnowledgeLibraryError.unsupportedSource = error else {
        return XCTFail("Expected unsupported image container, received \(error)")
      }
    }
  }

  func testRejectsRecognizedButUnsupportedImageType() throws {
    let tiffData = try makeImageData(width: 8, height: 6, type: "public.tiff")

    XCTAssertThrowsError(
      try KnowledgeImageOCRService().extract(
        data: tiffData, performsOCR: false)
    ) { error in
      guard case KnowledgeLibraryError.unsupportedSource(let reason) = error else {
        return XCTFail("Expected unsupported image type, received \(error)")
      }
      XCTAssertTrue(reason.contains("public.tiff"))
    }
  }

  func testSubGlyphImageSkipsVisionOCRAndPreservesMetadata() throws {
    let tinyPNG = try makePNG(width: 4, height: 4)
    let result = try KnowledgeImageOCRService().extract(data: tinyPNG, performsOCR: true)

    XCTAssertEqual(
      result.metadata,
      KnowledgeImageMetadata(
        imageTypeIdentifier: "public.png", pixelWidth: 4, pixelHeight: 4,
        frameCount: 1, recognizedRegionCount: 0)
    )
    XCTAssertTrue(result.sections.isEmpty)
    XCTAssertEqual(result.capturedText, "")
    XCTAssertEqual(result.warnings, ["图片未识别到文字。"])
  }

  private func makePNG(width: Int, height: Int) throws -> Data {
    try makeImageData(width: width, height: height, type: "public.png")
  }

  private func makeImageData(width: Int, height: Int, type: String) throws -> Data {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ))
    context.setFillColor(gray: 0.92, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(red: 0.1, green: 0.3, blue: 0.7, alpha: 1)
    context.fill(CGRect(x: 4, y: 4, width: width / 2, height: height / 2))
    let image = try XCTUnwrap(context.makeImage())
    let data = NSMutableData()
    let destination = try XCTUnwrap(
      CGImageDestinationCreateWithData(data, type as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    return data as Data
  }
}
