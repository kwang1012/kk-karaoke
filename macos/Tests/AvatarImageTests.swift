import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import KKaraoke

struct AvatarImageTests {
  private func picture(width: Int, height: Int, noisy: Bool = false) -> CGImage {
    let context = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    if noisy {
      for _ in 0..<400 {
        context.setFillColor(CGColor(red: .random(in: 0...1), green: .random(in: 0...1), blue: .random(in: 0...1), alpha: 1))
        context.fill(CGRect(x: .random(in: 0..<Double(width)), y: .random(in: 0..<Double(height)), width: 40, height: 40))
      }
    } else {
      context.setFillColor(CGColor(red: 0.9, green: 0.2, blue: 0.3, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
    return context.makeImage()!
  }

  @Test func aWidePictureBecomesASmallSquareJPEG() throws {
    let data = try AvatarImage.jpeg(from: picture(width: 1200, height: 600))
    #expect(data.prefix(3) == Data([0xFF, 0xD8, 0xFF]) && data.suffix(2) == Data([0xFF, 0xD9]))
    #expect(data.count <= AvatarImage.maxBytes)
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(image.width == AvatarImage.side && image.height == AvatarImage.side)
  }

  @Test func aBusyPictureStillFitsWhatTheServerAccepts() throws {
    let data = try AvatarImage.jpeg(from: picture(width: 900, height: 900, noisy: true))
    #expect(data.count <= AvatarImage.maxBytes)
  }

  @Test func aFileThatIsNotAPictureIsRefused() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("not-a-picture-\(UUID().uuidString).txt")
    try Data("hello".utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    #expect(throws: AvatarImage.Failure.self) { try AvatarImage.jpeg(from: file) }
  }
}
