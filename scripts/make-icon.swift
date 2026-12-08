import AppKit

let size = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                        bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, alpha: CGFloat = 1) -> CGColor {
    CGColor(red: red, green: green, blue: blue, alpha: alpha)
}

func rounded(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: height),
           cornerWidth: radius, cornerHeight: radius, transform: nil)
}

let tile = rounded(90, 90, 844, 844, 198)
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -18), blur: 29,
                  color: color(0.04, 0.15, 0.12, alpha: 0.28))
context.setFillColor(color(0.06, 0.27, 0.23))
context.addPath(tile)
context.fillPath()
context.restoreGState()

context.saveGState()
context.addPath(tile)
context.clip()
let gradient = CGGradient(colorsSpace: space, colors: [color(0.14, 0.39, 0.33), color(0.05, 0.20, 0.18)] as CFArray,
                          locations: [0, 1])!
context.drawLinearGradient(gradient, start: CGPoint(x: 120, y: 890), end: CGPoint(x: 880, y: 100), options: [])
context.restoreGState()

context.setLineWidth(28)
context.setStrokeColor(color(0.47, 0.88, 0.73))
context.addPath(rounded(286, 374, 340, 352, 65))
context.strokePath()

context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -14), blur: 26,
                  color: color(0.01, 0.10, 0.08, alpha: 0.38))
context.setFillColor(color(0.85, 0.99, 0.90))
context.addPath(rounded(396, 273, 340, 352, 65))
context.fillPath()
context.restoreGState()

context.setFillColor(color(0.20, 0.46, 0.38))
context.addPath(rounded(472, 481, 184, 23, 11.5))
context.addPath(rounded(472, 413, 125, 23, 11.5))
context.fillPath()

let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
