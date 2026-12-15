import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Turns a picture the person chose into what the server keeps: a small centered square, as JPEG.
enum AvatarImage {
  static let side = 256
  /// The server refuses more than 64 KB.
  static let maxBytes = 60 * 1024

  enum Failure: LocalizedError {
    case unreadable, tooLarge
    var errorDescription: String? {
      switch self {
      case .unreadable: tr("That file isn't a picture KKaraoke can read.")
      case .tooLarge: tr("That picture is too detailed. Try another one.")
      }
    }
  }

  static func jpeg(from file: URL) throws -> Data {
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: 1024,
        ] as CFDictionary)
    else { throw Failure.unreadable }
    return try jpeg(from: image)
  }

  static func jpeg(from image: CGImage) throws -> Data {
    let edge = min(image.width, image.height)
    guard edge > 0,
      let square = image.cropping(
        to: CGRect(x: (image.width - edge) / 2, y: (image.height - edge) / 2, width: edge, height: edge)),
      let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { throw Failure.unreadable }
    let frame = CGRect(x: 0, y: 0, width: side, height: side)
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))  // a transparent picture gets a white ground
    context.fill(frame)
    context.interpolationQuality = .high
    context.draw(square, in: frame)
    guard let scaled = context.makeImage() else { throw Failure.unreadable }
    for quality in [0.85, 0.7, 0.5] {
      let data = NSMutableData()
      guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
      else { throw Failure.unreadable }
      CGImageDestinationAddImage(
        destination, scaled, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
      guard CGImageDestinationFinalize(destination) else { throw Failure.unreadable }
      if data.length <= maxBytes { return data as Data }
    }
    throw Failure.tooLarge
  }
}

extension APIClient {
  /// Keeps the picture as the signed-in account's avatar. Answers with the address everyone can load it from.
  func uploadAvatar(_ jpeg: Data) async throws -> String {
    struct Response: Decodable { var path: String }
    var request = URLRequest(url: try url("avatars"), timeoutInterval: 30)
    request.httpMethod = "POST"
    request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
    request.httpBody = jpeg
    let (data, _) = try await send(request)
    return try url(try JSONDecoder().decode(Response.self, from: data).path).absoluteString
  }

  /// Deletes the uploaded picture (the account goes back to a bundled one). A miss is not worth reporting.
  func removeAvatar() async {
    var request = URLRequest(url: (try? url("avatars")) ?? baseURL, timeoutInterval: 20)
    request.httpMethod = "DELETE"
    _ = try? await send(request)
  }
}
