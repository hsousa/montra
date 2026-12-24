import Accelerate
import AppKit
import Metal
import RealityKit
import simd

/// Renders the phone offscreen. State is set from scratch for every frame, so a frame depends only on its arguments.
@MainActor final class Phone {
  struct Pose { var yaw: Float = 27; var elev: Float = 7; var lens: Float = 135 }
  struct Bitmap { var w: Int; var h: Int; var px: [Float] }   // premultiplied linear RGBA

  let device = MTLCreateSystemDefaultDevice()!
  let queue: MTLCommandQueue
  let main: RealityRenderer, shade: RealityRenderer
  let phone = Entity(), silhouette = Entity(), camera = Entity(), shadeCamera = Entity(), lamp = Entity()
  let floor: ModelEntity
  let points: [SIMD3<Float>]
  var lampShadow = DirectionalLightComponent.Shadow()

  static func srgb(_ hex: String) -> NSColor {
    let v = Int(hex.dropFirst(), radix: 16)!
    return NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
  }

  /// Look controls, so tuning needs no rebuild.
  struct Look: Decodable {
    var glass = "overlay"        // none | overlay
    var glassSpecular: Float = 0.3, emissive: Float = 1, lights: Float = 1.5, envWidth = 1024, quality = "normal", cube = 256
    init() {}
    enum K: String, CodingKey { case glass, glassSpecular, emissive, lights, envWidth, quality, cube }
    init(from d: Decoder) throws {
      let c = try d.container(keyedBy: K.self)
      glass = try c.decodeIfPresent(String.self, forKey: .glass) ?? glass
      glassSpecular = try c.decodeIfPresent(Float.self, forKey: .glassSpecular) ?? glassSpecular
      emissive = try c.decodeIfPresent(Float.self, forKey: .emissive) ?? emissive
      lights = try c.decodeIfPresent(Float.self, forKey: .lights) ?? lights
      envWidth = try c.decodeIfPresent(Int.self, forKey: .envWidth) ?? envWidth
      quality = try c.decodeIfPresent(String.self, forKey: .quality) ?? quality
      cube = try c.decodeIfPresent(Int.self, forKey: .cube) ?? cube
    }
  }

  init(glb: URL, screen: URL, tint: String, metallic: Float, roughness: Float, look: Look = Look()) throws {
    let clock = ContinuousClock.now
    func lap(_ s: String) { print("  \(s): \(ContinuousClock.now - clock)") }
    queue = device.makeCommandQueue()!
    main = try RealityRenderer(); shade = try RealityRenderer()
    let model = try GLB(url: glb)
    lap("glb")
    points = model.parts.flatMap { p in stride(from: 0, to: p.positions.count, by: 7).map { p.positions[$0] } }

    // Screen texture coordinates come from the OLED part's flat extents, as in the Blender script.
    let oled = model.parts.filter { $0.material == "OLED" }.flatMap(\.positions)
    let x0 = oled.map(\.x).min()!, x1 = oled.map(\.x).max()!, y0 = oled.map(\.y).min()!, y1 = oled.map(\.y).max()!
    let image = NSImage(contentsOf: screen)!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    let tex = try TextureResource(image: image, options: .init(semantic: .color, compression: .none, mipmapsMode: .allocateAndGenerateAll))
    lap("screen texture")
    let sampler = MTLSamplerDescriptor()
    sampler.minFilter = .linear; sampler.magFilter = .linear; sampler.mipFilter = .linear; sampler.maxAnisotropy = 16

    func pbr(_ c: NSColor, _ m: Float, _ r: Float) -> PhysicallyBasedMaterial {
      var p = PhysicallyBasedMaterial()
      p.baseColor = .init(tint: c); p.metallic = .init(floatLiteral: m); p.roughness = .init(floatLiteral: r); p.faceCulling = .none
      return p
    }
    let body = Self.srgb(tint)
    let black = NSColor.black
    for p in model.parts {
      var d = MeshDescriptor(name: p.material)
      d.positions = .init(p.positions); d.normals = .init(p.normals); d.primitives = .triangles(p.indices)
      var mat: any Material
      switch p.material {
      case "Anodized aluminum": mat = pbr(body, metallic, roughness)
      case "Glass tint": mat = pbr(body, 0.2, 0.12)   // the Camera Control's face and the back glass
      case "Frosted glass": mat = pbr(body, 0, 0.45)
      case "Plastic antena": mat = pbr(body.blended(withFraction: 0.12, of: .black)!, 0, 0.4)
      case "Display Frame": mat = pbr(black, 0, 0.05)
      case "OLED off": mat = pbr(black, 0, 0.12)
      case "Glass":
        var g = pbr(black, 0, 0.03); g.blending = .transparent(opacity: 0.0); g.faceCulling = .back; g.specular = .init(floatLiteral: look.glassSpecular)
        if look.glass != "overlay" { continue }
        mat = g
      case "OLED":
        d.textureCoordinates = .init(p.positions.map { SIMD2(($0.x - x0) / (x1 - x0), ($0.y - y0) / (y1 - y0)) })
        // `true` with tone mapping off gives the capture's exact colours; `false` pre-brightens them for a tone map.
        var u = UnlitMaterial(applyPostProcessToneMap: true)
        u.color = .init(tint: .white, texture: .init(tex, sampler: .init(sampler))); u.faceCulling = .none; mat = u
      case "Metal Screw", "Metal mesh": mat = pbr(.gray, 0.9, 0.2)
      case "LED", "Plastic LED": mat = pbr(.white, 0, 0.4)
      default: mat = pbr(black, 0, 0.1)
      }
      let mesh = try MeshResource.generate(from: [d])
      phone.addChild(ModelEntity(mesh: mesh, materials: [mat]))
      var hole = pbr(black, 0, 1); hole.specular = .init(floatLiteral: 0)
      let s = ModelEntity(mesh: mesh, materials: [hole])
      silhouette.addChild(s)
    }
    lap("meshes")
    main.cameraSettings.isToneMappingEnabled = false
    main.cameraSettings.colorBackground = .color(CGColor(gray: 0, alpha: 0))
    main.lighting.resource = try Studio.environment(look)
    lap("environment")
    main.entities.append(contentsOf: [phone, camera])
    main.activeCamera = camera

    shade.cameraSettings.isToneMappingEnabled = false
    shade.cameraSettings.colorBackground = .color(CGColor(gray: 0, alpha: 0))
    shade.lighting.resource = try Studio.black()
    var white = pbr(.white, 0, 1); white.specular = .init(floatLiteral: 0)
    floor = ModelEntity(mesh: .generatePlane(width: 8, depth: 8), materials: [white])
    var light = DirectionalLightComponent(color: .white, intensity: 2000)
    light.isRealWorldProxy = false
    lamp.components.set(light)
    var sh = DirectionalLightComponent.Shadow()
    sh.shadowProjection = .fixed(zNear: 0.01, zFar: 4, orthographicScale: 0.25)
    sh.depthBias = 1
    lampShadow = sh; lamp.components.set(sh)
    shade.entities.append(contentsOf: [silhouette, floor, lamp, shadeCamera])
    shade.activeCamera = shadeCamera
  }

  // MARK: geometry

  struct Shot { var eye: SIMD3<Float>; var view: simd_float4x4; var centre: SIMD3<Float>; var box: SIMD4<Float>; var focal: Float; var floorY: Float; var turn: simd_quatf }

  /// Same framing rule as the Blender script: the device's projection fills 62 % of a square frame.
  func solve(_ pose: Pose, fixedDistance: Float? = nil) -> Shot {
    let turn = simd_quatf(angle: -pose.yaw * .pi / 180, axis: [0, 1, 0])
    let pts = points.map { turn.act($0) }
    var lo = pts[0], hi = pts[0]
    for p in pts { lo = simd_min(lo, p); hi = simd_max(hi, p) }
    let c = (lo + hi) / 2, e = pose.elev * .pi / 180
    let dir = SIMD3<Float>(0, sin(e), cos(e)), focal = pose.lens / 18
    let up = SIMD3<Float>(0, cos(e), -sin(e))
    var dist = fixedDistance ?? 1.2, box = SIMD4<Float>()
    for i in 0..<5 {
      let eye = c + dir * dist
      var a = SIMD2<Float>(repeating: 9), b = -a
      for p in pts { let v = p - eye; let z = -simd_dot(v, dir); let q = SIMD2(v.x, simd_dot(v, up)) * focal / z; a = simd_min(a, q); b = simd_max(b, q) }
      box = SIMD4(a.x, a.y, b.x, b.y)
      if i < 4, fixedDistance == nil { dist *= max(b.x - a.x, b.y - a.y) / 2 / 0.62 }
    }
    let eye = c + dir * dist
    let look = simd_float4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(up, 0), SIMD4(dir, 0), SIMD4(eye, 1)))
    return Shot(eye: eye, view: look, centre: c, box: box, focal: focal, floorY: lo.y, turn: turn)
  }

  /// Projection of just the window `r` (min x, min y, max x, max y in square-frame NDC), shifted by a sub-pixel jitter.
  func projection(_ s: Shot, _ r: SIMD4<Float>, jitter: SIMD2<Float>) -> simd_float4x4 {
    let n: Float = 0.05, f: Float = 20
    let sx = 2 / (r.z - r.x), sy = 2 / (r.w - r.y)
    let ox = -(r.x + r.z) / 2 * sx + jitter.x, oy = -(r.y + r.w) / 2 * sy + jitter.y
    return simd_float4x4(columns: (SIMD4(s.focal * sx, 0, 0, 0), SIMD4(0, s.focal * sy, 0, 0), SIMD4(-ox, -oy, n / (f - n), -1), SIMD4(0, 0, f * n / (f - n), 0)))
  }

  // MARK: rendering

  func target(_ w: Int, _ h: Int) -> MTLTexture {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
    d.usage = [.renderTarget, .shaderRead, .shaderWrite]; d.storageMode = .shared
    return device.makeTexture(descriptor: d)!
  }

  func draw(_ r: RealityRenderer, into t: MTLTexture) async throws {
    let out = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: t))
    try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
      do { try r.updateAndRender(deltaTime: 0, cameraOutput: out, onComplete: { _ in k.resume() }) } catch { k.resume(throwing: error) }
    }
  }

  func add(_ t: MTLTexture, to acc: inout [Float], scale: Float) {
    let n = t.width * t.height * 4
    var half = [UInt16](repeating: 0, count: n), full = [Float](repeating: 0, count: n)
    t.getBytes(&half, bytesPerRow: t.width * 8, from: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0)
    half.withUnsafeMutableBytes { a in full.withUnsafeMutableBytes { b in
      var s = vImage_Buffer(data: a.baseAddress, height: vImagePixelCount(t.height), width: vImagePixelCount(t.width * 4), rowBytes: t.width * 8)
      var d = vImage_Buffer(data: b.baseAddress, height: vImagePixelCount(t.height), width: vImagePixelCount(t.width * 4), rowBytes: t.width * 16)
      vImageConvert_Planar16FtoPlanarF(&s, &d, 0)
    } }
    var k = scale
    vDSP_vsma(full, 1, &k, acc, 1, &acc, 1, vDSP_Length(n))
  }

  static func halton(_ i: Int, _ b: Int) -> Float {
    var f: Float = 1, r: Float = 0, i = i
    while i > 0 { f /= Float(b); r += f * Float(i % b); i /= b }
    return r
  }

  func render(_ shot: Shot, window r: SIMD4<Float>, w: Int, h: Int, samples: Int) async throws -> Bitmap {
    phone.orientation = shot.turn
    camera.transform = Transform(matrix: shot.view)
    let t = target(w, h)
    var acc = [Float](repeating: 0, count: w * h * 4)
    for i in 1...samples {
      let j = SIMD2(Self.halton(i, 2) - 0.5, Self.halton(i, 3) - 0.5) * 2 / SIMD2(Float(w), Float(h))
      camera.components.set(ProjectiveTransformCameraComponent(projectionMatrix: projection(shot, r, jitter: samples == 1 ? .zero : j)))
      try await draw(main, into: t)
      add(t, to: &acc, scale: 1 / Float(samples))
    }
    return Bitmap(w: w, h: h, px: acc)
  }

  /// Soft floor shadow: many hard shadows, from points spread over a 0.6 m softbox 1.5 m up, averaged.
  func shadow(_ shot: Shot, window r: SIMD4<Float>, w: Int, h: Int, samples: Int) async throws -> Bitmap {
    silhouette.orientation = shot.turn
    floor.position = [0, shot.floorY - 0.0002, 0]
    shadeCamera.transform = Transform(matrix: shot.view)
    shadeCamera.components.set(ProjectiveTransformCameraComponent(projectionMatrix: projection(shot, r, jitter: .zero)))
    let t = target(w, h)
    func light(_ u: Float, _ v: Float) { lamp.look(at: .zero, from: SIMD3(-0.05 + (u - 0.5) * 0.6, 1.5, 0.12 + (v - 0.5) * 0.6), relativeTo: nil) }
    var lit = [Float](repeating: 0, count: w * h * 4)
    // The unshadowed floor with the device's black outline in front: where it is dark, the floor is hidden.
    lamp.components.remove(DirectionalLightComponent.Shadow.self); light(0.5, 0.5)
    try await draw(shade, into: t); add(t, to: &lit, scale: 1)
    lamp.components.set(lampShadow)
    var acc = [Float](repeating: 0, count: w * h * 4)
    for i in 1...samples {
      light(Self.halton(i, 2), Self.halton(i, 3))
      try await draw(shade, into: t); add(t, to: &acc, scale: 1 / Float(samples))
    }
    // Fade out beyond the device, as the Blender driver does.
    func px(_ x: Float) -> Float { (x - r.x) / (r.z - r.x) * Float(w) }
    func py(_ y: Float) -> Float { (r.w - y) / (r.w - r.y) * Float(h) }
    let bx0 = px(shot.box.x), bx1 = px(shot.box.z), by0 = py(shot.box.w), by1 = py(shot.box.y), len = 0.35 * min(bx1 - bx0, by1 - by0)
    let full = (0..<w * h).reduce(Float(0)) { max($0, lit[$1 * 4 + 1]) }
    var a = [Float](repeating: -1, count: w * h)
    for p in 0..<w * h where lit[p * 4 + 1] > 0.6 * full { a[p] = min(1, max(0, 1 - acc[p * 4 + 1] / lit[p * 4 + 1])) }
    // Grow the shadow a little under the device, so the low-resolution outline never shows at its edge.
    for _ in 0..<6 {
      let old = a
      for y in 0..<h { for x in 0..<w where old[y * w + x] < 0 {
        var sum: Float = 0, n: Float = 0
        for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] where x + dx >= 0 && x + dx < w && y + dy >= 0 && y + dy < h {
          let v = old[(y + dy) * w + x + dx]; if v >= 0 { sum += v; n += 1 }
        }
        if n > 0 { a[y * w + x] = sum / n }
      } }
    }
    let k: Float = 3 / 255   // as the Blender driver: drop the faint tail, so no crop edge shows
    for p in 0..<w * h {
      let x = Float(p % w), y = Float(p / w)
      let d = min(1, hypotf(max(bx0 - x, 0, x - bx1), max(by0 - y, 0, y - by1)) / len), fade = 1 - d * d * (3 - 2 * d)
      acc[p * 4] = 0; acc[p * 4 + 1] = 0; acc[p * 4 + 2] = 0
      acc[p * 4 + 3] = max(0, (max(0, a[p]) * fade - k) / (1 - k))
    }
    return Bitmap(w: w, h: h, px: acc)
  }
}

/// The Blender rig as a painted environment: RealityKit has no area lights, so each softbox becomes a bright rectangle.
enum Studio {
  struct Box { var at: SIMD3<Float>; var w: Float; var h: Float; var watts: Float; var tint: SIMD3<Float> }
  // Positions in camera space (x right, y up, z towards the camera).
  static let boxes = [
    Box(at: [-1.6, 1.5, 1.1], w: 1.2, h: 1.6, watts: 110, tint: [1, 0.985, 0.97]),
    Box(at: [1.9, 0.4, 0.9], w: 2, h: 2, watts: 45, tint: [0.97, 0.985, 1]),
    Box(at: [0, 1.6, -0.4], w: 2, h: 0.25, watts: 32, tint: [1, 1, 1]),
    Box(at: [-0.9, 0.3, -1], w: 0.25, h: 1.6, watts: 20, tint: [1, 1, 1]),
    Box(at: [0.9, 0.3, -1], w: 0.25, h: 1.6, watts: 20, tint: [1, 1, 1]),
  ]

  static func radiance(_ d: SIMD3<Float>, _ gain: Float) -> SIMD3<Float> {
    let k = (d.y + 1) / 2
    let lo = SIMD3<Float>(0.015, 0.015, 0.016), mid = SIMD3<Float>(0.075, 0.075, 0.078), hi = SIMD3<Float>(0.36, 0.365, 0.375)
    var c = k < 0.5 ? lo + (mid - lo) * k * 2 : mid + (hi - mid) * (k - 0.5) * 2
    for b in boxes {
      let n = simd_normalize(b.at), den = simd_dot(d, n)
      guard den > 0.01 else { continue }
      let p = d * (simd_length(b.at) / den) - b.at
      let right = simd_normalize(simd_cross([0, 1, 0], n)), up = simd_cross(n, right)
      // A slightly soft edge avoids aliasing in the map.
      func edge(_ v: Float, _ half: Float) -> Float { min(1, max(0, (half - abs(v)) / 0.04 + 0.5)) }
      c += b.tint * gain * (b.watts / (.pi * b.w * b.h)) * edge(simd_dot(p, right), b.w / 2) * edge(simd_dot(p, up), b.h / 2)
    }
    return c
  }

  static func image(_ w: Int, _ h: Int, _ f: (SIMD3<Float>) -> SIMD3<Float>) -> CGImage {
    var px = [Float](repeating: 1, count: w * h * 4)
    for y in 0..<h { for x in 0..<w {
      let phi = (Float(x) + 0.5) / Float(w) * 2 * .pi - .pi, th = (Float(y) + 0.5) / Float(h) * .pi
      let c = f([sin(phi) * sin(th), cos(th), -cos(phi) * sin(th)])
      px[(y * w + x) * 4] = c.x; px[(y * w + x) * 4 + 1] = c.y; px[(y * w + x) * 4 + 2] = c.z
    } }
    return cgImage(px, w, h, CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)
  }

  @MainActor static func environment(_ l: Phone.Look) throws -> EnvironmentResource {
    try EnvironmentResource(equirectangular: image(l.envWidth, l.envWidth / 2) { radiance($0, l.lights) }, options: .init(samplingQuality: l.quality == "veryHigh" ? .veryHigh : l.quality == "high" ? .high : l.quality == "fast" ? .fast : .normal, specularCubeDimension: l.cube, compression: .none))
  }
  @MainActor static func black() throws -> EnvironmentResource {
    try EnvironmentResource(equirectangular: image(64, 32) { _ in .zero }, options: .init(compression: .none))
  }
}

func cgImage(_ px: [Float], _ w: Int, _ h: Int, _ cs: CGColorSpace) -> CGImage {
  let data = px.withUnsafeBufferPointer { Data(buffer: $0) }
  let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
  return CGImage(width: w, height: h, bitsPerComponent: 32, bitsPerPixel: 128, bytesPerRow: w * 16, space: cs, bitmapInfo: info,
                 provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
}
