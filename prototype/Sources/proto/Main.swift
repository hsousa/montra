import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

func load(_ u: URL) throws -> CGImage {
  guard let s = CGImageSourceCreateWithURL(u as CFURL, nil), let i = CGImageSourceCreateImageAtIndex(s, 0, nil) else { throw Failure("cannot read image \(u.path)") }
  // Untagged captures are sRGB.
  return i.colorSpace?.name == nil || i.colorSpace?.model != .rgb ? i.copy(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) ?? i : i
}

func bitmapContext(_ w: Int, _ h: Int, alpha: Bool) -> CGContext {
  CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)!
}

func write(_ i: CGImage, _ u: URL, alpha: Bool) throws {
  let c = bitmapContext(i.width, i.height, alpha: alpha)
  c.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height))
  let d = CGImageDestinationCreateWithURL(u as CFURL, UTType.png.identifier as CFString, 1, nil)!
  CGImageDestinationAddImage(d, c.makeImage()!, nil)
  guard CGImageDestinationFinalize(d) else { throw Failure("cannot write \(u.path)") }
}

/// Encodes linear premultiplied floats to 8-bit sRGB, blending in display space as browsers and Blender's PNG do.
func encode(_ dev: Phone.Bitmap, over sh: Phone.Bitmap?, opacity: Float) -> CGImage {
  func enc(_ v: Float) -> Float { let c = min(1, max(0, v)); return c <= 0.0031308 ? c * 12.92 : 1.055 * powf(c, 1 / 2.4) - 0.055 }
  var out = [UInt8](repeating: 0, count: dev.w * dev.h * 4)
  dev.px.withUnsafeBufferPointer { p in out.withUnsafeMutableBufferPointer { o in
    nonisolated(unsafe) let o = o
    DispatchQueue.concurrentPerform(iterations: dev.h) { y in
      for i in y * dev.w..<(y + 1) * dev.w {
        let a = min(1, p[i * 4 + 3]), s = sh.map { $0.px[i * 4 + 3] * opacity } ?? 0
        // RealityKit's linear output uses Display P3 primaries.
        let r = p[i * 4], g = p[i * 4 + 1], b = p[i * 4 + 2]
        let c = SIMD3(1.22494 * r - 0.22494 * g, -0.04206 * r + 1.04206 * g, -0.01964 * r - 0.07864 * g + 1.09828 * b)
        for k in 0..<3 { o[i * 4 + k] = UInt8(a > 0 ? enc(c[k] / a) * a * 255 + 0.5 : 0) }
        o[i * 4 + 3] = UInt8((a + s * (1 - a)) * 255 + 0.5)
      }
    }
  } }
  return CGImage(width: dev.w, height: dev.h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: dev.w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                 bitmapInfo: .init(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: CGDataProvider(data: Data(out) as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
}

@main @MainActor struct Proto {
  static func ms(_ since: ContinuousClock.Instant) -> Int { let c = (ContinuousClock.now - since).components; return Int(c.seconds * 1000) + Int(c.attoseconds / 1_000_000_000_000_000) }

  static func main() async {
    setvbuf(stdout, nil, _IOLBF, 0)
    do { try await run() } catch { FileHandle.standardError.write(Data("error: \(error)\n".utf8)); exit(1) }
  }

  static func run() async throws {
    let a = CommandLine.arguments
    guard a.count >= 4 else { throw Failure("usage: proto still <scene.json> <out.png> [time] | clip <scene.json> <out.mp4> | phone <config.json> <out.png>") }
    let input = URL(fileURLWithPath: a[2]), output = URL(fileURLWithPath: a[3]), base = input.deletingLastPathComponent()
    let clock = ContinuousClock.now
    if a[1] == "phone" { return try await phone(input, output, base, clock) }

    let scene = try JSONDecoder().decode(Scene.self, from: Data(contentsOf: input))
    var images: [String: CGImage] = [:], models: [Int: Phone] = [:]
    for (i, l) in scene.layers.enumerated() {
      if let s = l.src { images[s] = try load(base.appending(path: s)) }
      if l.type == "text" { let c = Copy(l); print("text layer \(i): \(c.lines.count) lines, \(Int(c.size))px, widths \(c.widths.map { Int($0) }) in \(Int(l.width!))") }
      if l.type == "device3d" { models[i] = try Phone(glb: base.appending(path: l.model!), screen: base.appending(path: l.screen!), tint: l.finish!, metallic: l.metallic ?? 0.55, roughness: l.roughness ?? 0.4, look: l.look ?? .init()) }
    }
    let w = Int(scene.canvas[0]), h = Int(scene.canvas[1])
    func frame(_ t: Double, _ samples: Int) async throws -> CGImage {
      var phones: [Int: CGImage] = [:]
      for (i, m) in models {
        let l = scene.layers[i], pw = Int(l.width!), ph = Int(l.height!)
        // A fixed distance keeps the phone the same size as it turns.
        let shot = m.solve(.init(yaw: Float(l.yaw?.at(t) ?? 0), elev: Float(l.elev?.at(t) ?? 5)), fixedDistance: l.distance ?? 1)
        let half = Float(0.66), wide = half * Float(pw) / Float(ph), win = SIMD4(-wide, -half, wide, half)
        let dev = try await m.render(shot, window: win, w: pw, h: ph, samples: samples)
        let sh = try await m.shadow(shot, window: win, w: pw / 4, h: ph / 4, samples: samples * 12)
        phones[i] = encode(dev, over: upscale(sh, pw, ph), opacity: 0.9)
      }
      let r = ImageRenderer(content: SceneView(scene: scene, t: t, images: images, phones: phones))
      r.scale = 1; r.isOpaque = true; r.colorMode = .nonLinear
      guard let i = r.cgImage else { throw Failure("SwiftUI produced no image") }
      guard i.width == w, i.height == h else { throw Failure("got \(i.width)x\(i.height), expected \(w)x\(h)") }
      return i
    }
    if a[1] == "still" {
      let i = try await frame(a.count > 4 ? Double(a[4])! : 0, 16)
      print("render \(ms(clock)) ms")
      try write(i, output, alpha: false)
      return print("wrote \(output.path) \(w)x\(h), total \(ms(clock)) ms")
    }
    // clip
    try? FileManager.default.removeItem(at: output)
    let fps = scene.fps ?? 30, n = Int((scene.duration ?? 3) * Double(fps))
    let writer = try AVAssetWriter(url: output, fileType: .mp4)
    let vin = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
      AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 16_000_000, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel],
      AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]])
    let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vin, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
    writer.add(vin); guard writer.startWriting() else { throw writer.error! }
    writer.startSession(atSourceTime: .zero)
    print("setup \(ms(clock)) ms")
    let t0 = ContinuousClock.now
    for f in 0..<n {
      let i = try await frame(Double(f) / Double(fps), 4)
      while !vin.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
      var pb: CVPixelBuffer?
      CVPixelBufferPoolCreatePixelBuffer(nil, ad.pixelBufferPool!, &pb)
      CVPixelBufferLockBaseAddress(pb!, [])
      let c = CGContext(data: CVPixelBufferGetBaseAddress(pb!), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb!), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
      c.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
      CVPixelBufferUnlockBaseAddress(pb!, [])
      guard ad.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: CMTimeScale(fps))) else { throw writer.error! }
    }
    vin.markAsFinished(); await writer.finishWriting()
    if let e = writer.error { throw e }
    print("wrote \(output.path): \(n) frames, \(ms(t0) / n) ms per frame, total \(ms(clock)) ms")
  }

  static func upscale(_ b: Phone.Bitmap, _ w: Int, _ h: Int) -> Phone.Bitmap {
    var out = [Float](repeating: 0, count: w * h * 4)
    let sx = Float(b.w) / Float(w), sy = Float(b.h) / Float(h)
    b.px.withUnsafeBufferPointer { p in out.withUnsafeMutableBufferPointer { o in
      nonisolated(unsafe) let o = o
      DispatchQueue.concurrentPerform(iterations: h) { y in
        let v = max(0, min(Float(b.h - 1), (Float(y) + 0.5) * sy - 0.5)), y0 = Int(v), y1 = min(b.h - 1, y0 + 1), fy = v - Float(y0)
        for x in 0..<w {
          let u = max(0, min(Float(b.w - 1), (Float(x) + 0.5) * sx - 0.5)), x0 = Int(u), x1 = min(b.w - 1, x0 + 1), fx = u - Float(x0)
          func at(_ x: Int, _ y: Int) -> Float { p[(y * b.w + x) * 4 + 3] }
          o[(y * w + x) * 4 + 3] = (at(x0, y0) * (1 - fx) + at(x1, y0) * fx) * (1 - fy) + (at(x0, y1) * (1 - fx) + at(x1, y1) * fx) * fy
        }
      }
    } }
    return .init(w: w, h: h, px: out)
  }

  struct PhoneConfig: Decodable { var model: String; var screen: String; var finish: String; var metallic: Float; var roughness: Float; var yaw: Float; var elev: Float; var width: Int; var height: Int; var window: [Float]?; var samples: Int; var shadowSamples: Int; var shadow: Float; var look: Phone.Look? }

  static func phone(_ input: URL, _ output: URL, _ base: URL, _ clock: ContinuousClock.Instant) async throws {
    let c = try JSONDecoder().decode(PhoneConfig.self, from: Data(contentsOf: input))
    let p = try Phone(glb: base.appending(path: c.model), screen: base.appending(path: c.screen), tint: c.finish, metallic: c.metallic, roughness: c.roughness, look: c.look ?? .init())
    print("setup \(ms(clock)) ms")
    let shot = p.solve(.init(yaw: c.yaw, elev: c.elev))
    let b = shot.box, W = b.z - b.x, H = b.w - b.y, m = 0.12 * max(W, H)
    // The Blender script's crop for a floor shadow.
    let win = c.window.map { SIMD4($0[0], $0[1], $0[2], $0[3]) } ?? SIMD4(max(-1, b.x - m * 1.7), max(-1, b.y - m * 1.4), min(1, b.z + m * 1.7), min(1, b.w + m * 0.6))
    print("device box \(b), window \(win)")
    var t = ContinuousClock.now
    let dev = try await p.render(shot, window: win, w: c.width, h: c.height, samples: c.samples)
    print("device pass \(ms(t)) ms"); t = .now
    let sh = try await p.shadow(shot, window: win, w: c.width / 4, h: c.height / 4, samples: c.shadowSamples)
    print("shadow pass \(ms(t)) ms")
    try write(encode(dev, over: upscale(sh, c.width, c.height), opacity: c.shadow), output, alpha: true)
    print("wrote \(output.path), total \(ms(clock)) ms")
  }
}
