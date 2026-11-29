import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

enum QRCode {
  /// A QR code for `text`, drawn sharp at any size.
  static func image(for text: String) -> CGImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(text.utf8)
    filter.correctionLevel = "M"
    guard let output = filter.outputImage else { return nil }
    let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
    // Rasterize here rather than handing SwiftUI a lazy Core Image representation that
    // compiles its renderer on the first sheet draw. QR codes do not need the GPU.
    let context = CIContext(options: [.useSoftwareRenderer: true])
    return context.createCGImage(scaled, from: scaled.extent)
  }
}

struct QRCodeView: View {
  var text: String
  var size: CGFloat = 160
  @State private var image: CGImage?

  var body: some View {
    Group {
      if let image {
        Image(decorative: image, scale: 1).interpolation(.none).resizable()
      } else {
        Color.white
      }
    }
    .frame(width: size, height: size)
    .padding(10).background(.white, in: RoundedRectangle(cornerRadius: 12))
    .accessibilityLabel("QR code to join the room")
    .task(id: text) {
      image = nil
      let value = text
      let result = await Task.detached(priority: .utility) { QRCode.image(for: value) }.value
      guard !Task.isCancelled else { return }
      image = result
    }
  }
}

/// The QR code in the app's look, as on the Android TV: round dots, rounded corner markers, and the logo in the
/// middle. It is made with the highest error correction, so covering its centre is safe.
struct StyledQRCode: View {
  var text: String
  var size: CGFloat
  @State private var modules: [[Bool]]?

  var body: some View {
    ZStack {
      Canvas { context, canvasSize in
        guard let modules, let n = modules.first?.count, n > 0 else { return }
        let pad = canvasSize.width * 0.07
        let cell = (canvasSize.width - pad * 2) / CGFloat(n)
        let ink = Color(red: 0.086, green: 0.071, blue: 0.102)
        func rect(_ x: CGFloat, _ y: CGFloat, _ side: CGFloat, _ radius: CGFloat, _ color: Color) {
          context.fill(
            Path(roundedRect: CGRect(x: pad + x * cell, y: pad + y * cell, width: side * cell, height: side * cell),
              cornerRadius: radius * cell), with: .color(color))
        }
        func marker(_ x: Int, _ y: Int) {
          rect(CGFloat(x), CGFloat(y), 7, 2.2, ink)
          rect(CGFloat(x) + 1, CGFloat(y) + 1, 5, 1.4, .white)
          rect(CGFloat(x) + 2, CGFloat(y) + 2, 3, 1, AppTheme.accent)
        }
        marker(0, 0); marker(n - 7, 0); marker(0, n - 7)
        let mid = CGFloat(n) / 2
        let hole = CGFloat(n) * 0.2
        for y in 0..<n {
          for x in 0..<n where modules[y][x] {
            if (x < 8 && y < 8) || (x >= n - 8 && y < 8) || (x < 8 && y >= n - 8) { continue }
            if abs(CGFloat(x) + 0.5 - mid) < hole / 2 + 0.5, abs(CGFloat(y) + 0.5 - mid) < hole / 2 + 0.5 { continue }
            let d = cell * 0.92
            context.fill(
              Path(ellipseIn: CGRect(x: pad + (CGFloat(x) + 0.5) * cell - d / 2, y: pad + (CGFloat(y) + 0.5) * cell - d / 2, width: d, height: d)),
              with: .color(ink))
          }
        }
        let logo = (hole + 1) * cell
        context.fill(
          Path(roundedRect: CGRect(x: canvasSize.width / 2 - logo / 2, y: canvasSize.height / 2 - logo / 2, width: logo, height: logo),
            cornerRadius: logo * 0.28), with: .color(.white))
      }
      Image("AppLogo").resizable().frame(width: size * 0.2, height: size * 0.2)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.05))
    }
    .frame(width: size, height: size)
    .background(.white, in: RoundedRectangle(cornerRadius: size * 0.12))
    .accessibilityLabel("QR code to join the room")
    .task(id: text) {
      let value = text
      let result = await Task.detached(priority: .utility) { QRCode.modules(for: value) }.value
      guard !Task.isCancelled else { return }
      modules = result
    }
  }
}

extension QRCode {
  /// The dark squares of a QR code for `text`, with no margin around them.
  static func modules(for text: String) -> [[Bool]]? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(text.utf8)
    filter.correctionLevel = "H"
    guard let output = filter.outputImage else { return nil }
    let context = CIContext(options: [.useSoftwareRenderer: true])
    guard let image = context.createCGImage(output, from: output.extent) else { return nil }
    let w = image.width, h = image.height
    var pixels = [UInt8](repeating: 255, count: w * h)
    guard
      let bitmap = CGContext(
        data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
    else { return nil }
    bitmap.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    var minX = w, maxX = -1, minY = h, maxY = -1
    for y in 0..<h { for x in 0..<w where pixels[y * w + x] < 128 {
      minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
    } }
    guard maxX >= minX, maxY >= minY else { return nil }
    let n = max(maxX - minX, maxY - minY) + 1
    return (0..<n).map { y in (0..<n).map { x in
      let px = minX + x, py = minY + y
      return px < w && py < h && pixels[py * w + px] < 128
    } }
  }
}
