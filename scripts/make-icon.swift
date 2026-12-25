// Icono de LoopGrid (Mac) y LoopGrid Pad (iPad): un loop que termina en un pad.
//   swiftc -o /tmp/make-icon scripts/make-icon.swift && /tmp/make-icon <salida.png> [mac|ios]
// "ios": a sangre (el sistema recorta las esquinas). "mac": cuadrado redondeado con margen,
// como piden las plantillas de macOS.
import AppKit

let out = CommandLine.arguments[1]
let mac = CommandLine.arguments.count > 2 && CommandLine.arguments[2] == "mac"
let S: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(S), pixelsHigh: Int(S), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

// Fondo: negro liso.
let body = mac ? NSRect(x: 100, y: 100, width: 824, height: 824) : NSRect(x: 0, y: 0, width: S, height: S)
let bodyPath = mac ? NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185) : NSBezierPath(rect: body)
NSColor(white: 0.07, alpha: 1).setFill()
bodyPath.fill()

let scale = body.width / S
let c = CGPoint(x: body.midX, y: body.midY)
let r: CGFloat = 250 * scale
let line: CGFloat = 78 * scale

// El loop: un anillo abierto arriba a la derecha.
ctx.setLineCap(.round)
ctx.setLineWidth(line)
ctx.setStrokeColor(NSColor(white: 0.93, alpha: 1).cgColor)
let start: CGFloat = 70 * .pi / 180, end: CGFloat = 20 * .pi / 180
ctx.addArc(center: c, radius: r, startAngle: start, endAngle: end + 2 * .pi, clockwise: false)
ctx.strokePath()

// El pad: donde termina el loop, en verde (el color de "suena" en las dos apps).
let a: CGFloat = 45 * .pi / 180
let side: CGFloat = 150 * scale
let pc = CGPoint(x: c.x + r * cos(a), y: c.y + r * sin(a))
let pad = NSRect(x: pc.x - side / 2, y: pc.y - side / 2, width: side, height: side)
NSColor(calibratedRed: 0.38, green: 0.80, blue: 0.43, alpha: 1).setFill()
NSBezierPath(roundedRect: pad, xRadius: 30 * scale, yRadius: 30 * scale).fill()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
