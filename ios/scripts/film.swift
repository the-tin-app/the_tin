// Temporary: contact sheets from a screen recording. film.swift <mov> <start epoch> <marks file> <out dir>
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO

let a = CommandLine.arguments
let asset = AVURLAsset(url: URL(fileURLWithPath: a[1]))
let start = Double(a[2])!, marks = try! String(contentsOfFile: a[3], encoding: .utf8)
let gen = AVAssetImageGenerator(asset: asset)
gen.requestedTimeToleranceBefore = .zero
gen.requestedTimeToleranceAfter = .zero
gen.maximumSize = CGSize(width: 260, height: 560)
func frame(_ t: Double) -> CGImage? { t < 0 ? nil : try? gen.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil) }
func small(_ i: CGImage) -> [UInt8] {
    var b = [UInt8](repeating: 0, count: 26 * 56)
    let c = CGContext(data: &b, width: 26, height: 56, bitsPerComponent: 8, bytesPerRow: 26, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
    c.draw(i, in: CGRect(x: 0, y: 0, width: 26, height: 56)); return b
}
func differs(_ x: [UInt8], _ y: [UInt8]) -> Double { zip(x, y).reduce(0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(x.count) }
print("duration", asset.duration.seconds)
for line in marks.split(separator: "\n") {
    let p = line.split(separator: " "); guard p.count == 3, !p[1].hasPrefix("x") else { continue }
    let t = Double(p[2])! - start, long = p[1].hasPrefix("long")
    guard let first = frame(t - 0.1) ?? frame(t) else { print("no frame", line); continue }
    let base = small(first)
    var from = t
    // XCTest can take a minute to find what it presses, so a long one is looked for further on.
    let scan = long ? 0.15 : 0.04
    for i in 0..<(long ? 600 : 70) { if let f = frame(t + Double(i) * scan), differs(small(f), base) > 2 { from = t + Double(i) * scan - 0.15; break } }
    let step = long ? 0.22 : 0.045, count = long ? 24 : 16, rows = count / 8
    let shots = (0..<count).compactMap { frame(from + Double($0) * step) }
    guard let w = shots.first?.width, let h = shots.first?.height else { continue }
    let c = CGContext(data: nil, width: (w + 4) * 8, height: (h + 4) * rows, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    for (i, s) in shots.enumerated() { c.draw(s, in: CGRect(x: (i % 8) * (w + 4), y: (rows - 1 - i / 8) * (h + 4), width: w, height: h)) }
    let out = URL(fileURLWithPath: a[4]).appendingPathComponent("\(p[1]).jpg")
    let d = CGImageDestinationCreateWithURL(out as CFURL, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(d, c.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
    CGImageDestinationFinalize(d)
}
