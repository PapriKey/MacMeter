// 生成不同像素尺寸的应用图标。示例 swift Tools/gen_icon.swift icon.png 1024
import Foundation
import CoreGraphics
import ImageIO

let size = CommandLine.arguments.count > 2 ? Int(CommandLine.arguments[2])! : 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)

func color(_ rgb: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: alpha)
}

func layer(_ frame: CGRect, radius: CGFloat, stops: [CGColor], shadow: CGColor) {
    let path = CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.saveGState()
    let scale = CGFloat(size) / 1024
    ctx.setShadow(offset: CGSize(width: 0, height: -12 * scale), blur: scale * 20, color: shadow)
    ctx.setFillColor(stops.last!)
    ctx.addPath(path)
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let grad = CGGradient(colorsSpace: cs, colors: stops as CFArray, locations: nil)!
    ctx.drawLinearGradient(grad, start: CGPoint(x: frame.midX - frame.width * 0.28, y: frame.maxY),
                           end: CGPoint(x: frame.midX + frame.width * 0.28, y: frame.minY), options: [])
    ctx.setStrokeColor(color(0xffffff, 0.64))
    ctx.setLineWidth(9)
    ctx.addPath(path)
    ctx.strokePath()
    ctx.restoreGState()
}

layer(CGRect(x: 100, y: 100, width: 824, height: 824), radius: 188,
      stops: [color(0xffffff), color(0xf6faff), color(0xd2e0f4)], shadow: color(0x152747, 0.25))
let bars: [(CGFloat, Int, Int, Int)] = [(262,0x6df1d8,0x1fd2ad,0x00a290),
                                      (532,0x7ad7ff,0x179aff,0x085dea),
                                      (388,0xaca6ff,0x7970ff,0x5335d8)]
for (i, bar) in bars.enumerated() {
    layer(CGRect(x: 233 + CGFloat(i) * 202, y: 246, width: 154, height: bar.0), radius: 46,
          stops: [color(bar.1),color(bar.2),color(bar.3)], shadow: color(bar.3, 0.29))
}
let url = URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL
guard let image = ctx.makeImage(),
      let dest = CGImageDestinationCreateWithURL(url, "public.png" as CFString, 1, nil) else { exit(2) }
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else { exit(3) }
