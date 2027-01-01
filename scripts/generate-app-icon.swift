#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count == 2 else {
    fputs("usage: generate-app-icon.swift <output-dir.iconset>\n", stderr)
    exit(1)
}

let outputDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

func drawTriModeIcon(in ctx: CGContext, size: CGFloat) {
    let s = size / 120.0
    ctx.saveGState()
    ctx.translateBy(x: 0, y: size)
    ctx.scaleBy(x: s, y: -s)

    let tileRect = CGRect(x: 10, y: 10, width: 100, height: 100)
    let tilePath = CGPath(roundedRect: tileRect, cornerWidth: 22.5, cornerHeight: 22.5, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -2.2 * s), blur: 5.5 * s, color: CGColor(gray: 0, alpha: 0.38))
    ctx.addPath(tilePath)
    ctx.setFillColor(CGColor(red: 0.08, green: 0.11, blue: 0.17, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    if let bgGradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(red: 0.18, green: 0.25, blue: 0.36, alpha: 1),
            CGColor(red: 0.07, green: 0.09, blue: 0.15, alpha: 1),
        ] as CFArray,
        locations: [0, 1]
    ) {
        ctx.drawLinearGradient(
            bgGradient,
            start: CGPoint(x: 60, y: 10),
            end: CGPoint(x: 60, y: 110),
            options: []
        )
    }

    let highlightRect = CGRect(x: 10, y: 10, width: 100, height: 42)
    if let sheen = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.11),
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.0),
        ] as CFArray,
        locations: [0, 1]
    ) {
        ctx.drawLinearGradient(
            sheen,
            start: CGPoint(x: 60, y: highlightRect.minY),
            end: CGPoint(x: 60, y: highlightRect.maxY),
            options: []
        )
    }
    ctx.restoreGState()

    ctx.addPath(tilePath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.18))
    ctx.setLineWidth(1.4)
    ctx.strokePath()

    let trackRect = CGRect(x: 20, y: 41, width: 80, height: 38)
    let trackPath = CGPath(roundedRect: trackRect, cornerWidth: 19, cornerHeight: 19, transform: nil)
    ctx.addPath(trackPath)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.09))
    ctx.fillPath()
    ctx.addPath(trackPath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.16))
    ctx.setLineWidth(1.2)
    ctx.strokePath()

    let pillRect = CGRect(x: 46, y: 45, width: 28, height: 30)
    let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 14, cornerHeight: 14, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 4.0 * s, color: CGColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 0.5))
    ctx.addPath(pillPath)
    ctx.clip()
    if let pillGradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 1),
            CGColor(red: 0.23, green: 0.51, blue: 0.96, alpha: 1),
        ] as CFArray,
        locations: [0, 1]
    ) {
        ctx.drawLinearGradient(
            pillGradient,
            start: CGPoint(x: pillRect.minX, y: pillRect.minY),
            end: CGPoint(x: pillRect.maxX, y: pillRect.maxY),
            options: []
        )
    }
    ctx.restoreGState()

    if size >= 64 {
        let muted = CGColor(red: 1, green: 1, blue: 1, alpha: 0.56)

        let house = CGMutablePath()
        house.move(to: CGPoint(x: 33.5, y: 54.5))
        house.addLine(to: CGPoint(x: 28.0, y: 59.0))
        house.addLine(to: CGPoint(x: 29.4, y: 59.0))
        house.addLine(to: CGPoint(x: 29.4, y: 64.5))
        house.addLine(to: CGPoint(x: 32.1, y: 64.5))
        house.addLine(to: CGPoint(x: 32.1, y: 61.2))
        house.addLine(to: CGPoint(x: 34.9, y: 61.2))
        house.addLine(to: CGPoint(x: 34.9, y: 64.5))
        house.addLine(to: CGPoint(x: 37.6, y: 64.5))
        house.addLine(to: CGPoint(x: 37.6, y: 59.0))
        house.addLine(to: CGPoint(x: 39.0, y: 59.0))
        house.closeSubpath()
        ctx.addPath(house)
        ctx.setFillColor(muted)
        ctx.fillPath()

        let shield = CGMutablePath()
        shield.move(to: CGPoint(x: 60.0, y: 52.8))
        shield.addLine(to: CGPoint(x: 54.6, y: 55.1))
        shield.addLine(to: CGPoint(x: 54.6, y: 59.2))
        shield.addCurve(
            to: CGPoint(x: 60.0, y: 66.8),
            control1: CGPoint(x: 54.6, y: 62.9),
            control2: CGPoint(x: 56.9, y: 65.8)
        )
        shield.addCurve(
            to: CGPoint(x: 65.4, y: 59.2),
            control1: CGPoint(x: 63.1, y: 65.8),
            control2: CGPoint(x: 65.4, y: 62.9)
        )
        shield.addLine(to: CGPoint(x: 65.4, y: 55.1))
        shield.closeSubpath()

        let bolt = CGMutablePath()
        bolt.move(to: CGPoint(x: 60.9, y: 55.8))
        bolt.addLine(to: CGPoint(x: 57.7, y: 60.1))
        bolt.addLine(to: CGPoint(x: 59.9, y: 60.1))
        bolt.addLine(to: CGPoint(x: 59.1, y: 63.6))
        bolt.addLine(to: CGPoint(x: 62.4, y: 59.2))
        bolt.addLine(to: CGPoint(x: 60.2, y: 59.2))
        bolt.closeSubpath()

        ctx.addPath(shield)
        ctx.addPath(bolt)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fillPath(using: .evenOdd)

        let plane = CGMutablePath()
        plane.move(to: CGPoint(x: 91.5, y: 55.0))
        plane.addLine(to: CGPoint(x: 82.0, y: 59.1))
        plane.addLine(to: CGPoint(x: 85.6, y: 60.6))
        plane.addLine(to: CGPoint(x: 87.1, y: 64.2))
        plane.closeSubpath()
        ctx.addPath(plane)
        ctx.setFillColor(muted)
        ctx.fillPath()

        let dotY: CGFloat = 91.0
        for (x, active) in [(49.0, false), (60.0, true), (71.0, false)] {
            ctx.setFillColor(
                active
                    ? CGColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 1)
                    : CGColor(red: 1, green: 1, blue: 1, alpha: 0.28)
            )
            ctx.fillEllipse(in: CGRect(x: x - 2.6, y: dotY - 2.6, width: 5.2, height: 5.2))
        }
    }

    ctx.restoreGState()
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (filename, px) in specs {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ), let graphicsContext = NSGraphicsContext(bitmapImageRep: rep) else {
        fputs("error: failed to allocate bitmap for \(filename)\n", stderr)
        exit(1)
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphicsContext
    drawTriModeIcon(in: graphicsContext.cgContext, size: CGFloat(px))
    NSGraphicsContext.restoreGraphicsState()

    guard let png = rep.representation(using: .png, properties: [:]) else {
        fputs("error: failed to encode PNG for \(filename)\n", stderr)
        exit(1)
    }
    try png.write(to: outputDir.appendingPathComponent(filename))
}
