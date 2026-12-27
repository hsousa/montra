import Accelerate
import AppKit
import Metal
import MontraCore
import RealityKit
import simd

/// One picture of a model: measured at once, drawn only when the slide is.
final class ModelShot {
    let model: Model, stand: Model.Stand, finish: String, color: Paint?, capture: CGImage, ground: Double
    /// Of the device alone, in whole pixels, so that nothing is resampled when it is put on the slide.
    let height: Double
    let width: Double
    /// The whole picture with its shadow, from the layer's top left corner.
    let frame: CGRect
    /// How far the shadow may reach around the device.
    fileprivate let room: Double
    /// The layer's top left corner in the camera's picture, and one pixel there.
    fileprivate let corner: SIMD2<Float>, unit: Float
    fileprivate let view: View
    private(set) var image: CGImage?

    /// The device facing the camera. A moving one is drawn from that far, at that size, however it is turned.
    struct Front {
        fileprivate var distance: Float, box: SIMD4<Float>
        init(_ stand: Model.Stand) {
            let view = View(stand, turn: 0, tilt: 0)
            (distance, box) = (view.distance, view.box)
        }
        /// Of a layer of this width.
        func height(_ width: Double) -> Double { (width / Double(box.z - box.x) * Double(box.w - box.y)).rounded(.up) }
    }

    /// - front: for a device that moves: the layer's size is then that of the device facing the camera.
    init(model: Model, stand: Model.Stand, layer: Layer, capture: CGImage, front: Front? = nil) {
        (self.model, self.stand, self.capture) = (model, stand, capture)
        finish = layer.finish ?? model.about.finish
        if case .color(let paint)? = layer.fill { color = paint } else { color = nil }
        view = View(stand, turn: Float(layer.turn ?? 0), tilt: Float(layer.tilt ?? 0), distance: front?.distance)
        let box = view.box, tilt = layer.tilt ?? 0
        // Seen level or from below, there is no ground to see. One that moves past that doesn't lose its shadow at once.
        ground = tilt > 0 ? (layer.ground ?? 0.9) * (front == nil ? 1 : min(1, tilt / 4)) : 0
        guard let front else {
            let scale = layer.width / Double(box.z - box.x), tall = scale * Double(box.w - box.y)
            (width, height) = (layer.width, tall.rounded(.up))
            room = ground > 0 ? (0.35 * min(layer.width, tall)).rounded(.up) : 2
            frame = CGRect(x: -room, y: -2, width: layer.width.rounded(.up) + 2 * room, height: height + 2 + room)
            (corner, unit) = (SIMD2(box.x, box.w), (box.z - box.x) / Float(layer.width))
            return
        }
        (width, height) = (layer.width, front.height(layer.width))
        (corner, unit) = (SIMD2(front.box.x, front.box.w), (front.box.z - front.box.x) / Float(layer.width))
        room = ground > 0 ? (0.35 * min(width, height)).rounded(.up) : 2
        let left = (Double((box.x - corner.x) / unit) - room).rounded(.down), top = (Double((corner.y - box.w) / unit) - 2).rounded(.down)
        frame = CGRect(x: left, y: top, width: (Double((box.z - corner.x) / unit) + room).rounded(.up) - left, height: (Double((corner.y - box.y) / unit) + room).rounded(.up) - top)
    }

    func render(in studio: () throws -> Studio) throws {
        guard image == nil else { return }
        let studio = try studio()
        // RealityKit wants the main thread.
        nonisolated(unsafe) let shot = self
        let draw = { @Sendable in Result { try MainActor.assumeIsolated { shot.image = try studio.picture(shot) } } }
        try (Thread.isMainThread ? draw() : DispatchQueue.main.sync(execute: draw)).get()
    }

    /// Where the camera is. It and the lights stay; the device turns.
    fileprivate struct View {
        var camera: simd_float4x4
        /// The device in the picture: left, bottom, right, top.
        var box: SIMD4<Float>
        var floor: Float
        var turn: simd_quatf
        var distance: Float
        /// A long lens, 135 mm on full frame, as in product photos.
        static let lens: Float = 135 / 18

        init(_ stand: Model.Stand, turn degrees: Float, tilt: Float, distance fixed: Float? = nil) {
            let turn = simd_quatf(angle: -degrees * .pi / 180, axis: [0, 1, 0]), points = stand.parts.flatMap { $0.positions.map(turn.act) }
            var low = points[0], high = points[0]
            for point in points { (low, high) = (simd_min(low, point), simd_max(high, point)) }
            let middle = (low + high) / 2, angle = tilt * .pi / 180
            let away = SIMD3<Float>(0, sin(angle), cos(angle)), up = SIMD3<Float>(0, cos(angle), -sin(angle))
            var distance = fixed ?? 1.2, box = SIMD4<Float>()
            for step in (fixed == nil ? 0 : 4)..<5 {
                let eye = middle + away * distance
                box = [.infinity, .infinity, -.infinity, -.infinity]
                for point in points {
                    let ray = point - eye, at = SIMD2(ray.x, simd_dot(ray, up)) * Self.lens / -simd_dot(ray, away)
                    box = [min(box.x, at.x), min(box.y, at.y), max(box.z, at.x), max(box.w, at.y)]
                }
                if step < 4 { distance *= max(box.z - box.x, box.w - box.y) / 2 / 0.62 }
            }
            let eye = middle + away * distance
            camera = simd_float4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(up, 0), SIMD4(away, 0), SIMD4(eye, 1)))
            (self.box, self.floor, self.turn, self.distance) = (box, low.y, turn, distance)
        }
    }
}

/// Draws models with RealityKit, without a window. Every picture starts from nothing, so it depends only on its shot.
@MainActor final class Studio {
    /// Linear, premultiplied.
    private struct Bitmap { var width: Int; var height: Int; var pixels: [Float] }
    private let device: any MTLDevice
    private let main: RealityRenderer, shade: RealityRenderer
    private let camera = Entity(), low = Entity(), lamp = Entity(), floor: ModelEntity
    private var hard = DirectionalLightComponent.Shadow()

    nonisolated static let failed = MontraError(.runFailed, "the 3D device could not be drawn", fix: "Run it again; if the Mac is very busy, wait until it isn't.")

    nonisolated static func open() throws -> Studio {
        let make = { @Sendable in Result { try MainActor.assumeIsolated { try Studio() } } }
        return try (Thread.isMainThread ? make() : DispatchQueue.main.sync(execute: make)).get()
    }

    private init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw MontraError(.runFailed, "3D devices need a graphics processor, and this Mac has none", fix: "Use device layers, or run it on another Mac.") }
        self.device = device
        main = try RealityRenderer()
        shade = try RealityRenderer()
        for renderer in [main, shade] {
            renderer.cameraSettings.isToneMappingEnabled = false
            renderer.cameraSettings.colorBackground = .color(CGColor(gray: 0, alpha: 0))
        }
        main.lighting.resource = try Self.surroundings(1024, Self.light)
        main.entities.append(camera)
        main.activeCamera = camera
        shade.lighting.resource = try Self.surroundings(64) { _ in .zero }
        floor = ModelEntity(mesh: .generatePlane(width: 8, depth: 8), materials: [Self.material(.one, 0, 1, 0)])
        lamp.components.set(DirectionalLightComponent(color: .white, intensity: 2000))
        hard.shadowProjection = .fixed(zNear: 0.01, zFar: 4, orthographicScale: 0.25)
        hard.depthBias = 1
        shade.entities.append(contentsOf: [floor, lamp, low])
        shade.activeCamera = low
    }

    func picture(_ shot: ModelShot) throws -> CGImage {
        let body = Entity(), outline = Entity()
        for part in shot.stand.parts {
            var mesh = MeshDescriptor(name: part.material)
            mesh.positions = .init(part.positions)
            mesh.normals = .init(part.normals)
            mesh.primitives = .triangles(part.indices)
            let surface = shot.model.surface(part.material, finish: shot.finish, color: shot.color)
            let isScreen = part.material == shot.stand.screen
            var material: any RealityKit.Material = Self.material(surface.color, surface.metallic, surface.roughness, surface.specular)
            if isScreen {
                let glass = shot.stand.glass
                mesh.textureCoordinates = .init(part.positions.map { SIMD2(($0.x - glass.x) / (glass.z - glass.x), ($0.y - glass.y) / (glass.w - glass.y)) })
                material = try Self.screen(shot.capture)
            }
            let made = try MeshResource.generate(from: [mesh])
            body.addChild(ModelEntity(mesh: made, materials: [material]))
            outline.addChild(ModelEntity(mesh: made, materials: [Self.material(.zero, 0, 1, 0)]))
        }
        main.entities.append(body)
        shade.entities.append(outline)
        defer { body.removeFromParent(); outline.removeFromParent(); main.entities.removeAll { $0 === body }; shade.entities.removeAll { $0 === outline } }
        for entity in [body, outline] { entity.orientation = shot.view.turn }

        // The part of the camera's picture to draw.
        let (width, height) = (Int(shot.frame.width), Int(shot.frame.height)), unit = shot.unit
        let left = shot.corner.x + Float(shot.frame.minX) * unit, top = shot.corner.y - Float(shot.frame.minY) * unit
        let window = SIMD4(left, top - Float(height) * unit, left + Float(width) * unit, top)
        let device = try photograph(shot, window, width, height)
        let shadow = shot.ground > 0 ? try shadow(shot, window, width, height) : nil
        guard let image = Self.join(device, shadow, Float(shot.ground)) else { throw Self.failed }
        return image
    }

    // MARK: surfaces

    private static func material(_ color: SIMD3<Float>, _ metallic: Float, _ roughness: Float, _ specular: Float) -> PhysicallyBasedMaterial {
        var made = PhysicallyBasedMaterial()
        made.baseColor = .init(tint: NSColor(srgbRed: CGFloat(color.x), green: CGFloat(color.y), blue: CGFloat(color.z), alpha: 1))
        made.metallic = .init(floatLiteral: metallic)
        made.roughness = .init(floatLiteral: roughness)
        made.specular = .init(floatLiteral: specular)
        made.faceCulling = .none
        return made
    }

    private static func screen(_ capture: CGImage) throws -> UnlitMaterial {
        guard let image = Picture.make(capture.width, capture.height, { $0.draw(capture, in: CGRect(x: 0, y: 0, width: capture.width, height: capture.height)) }) else { throw failed }
        let texture = try TextureResource(image: image, options: .init(semantic: .color, compression: .none, mipmapsMode: .allocateAndGenerateAll))
        let sampler = MTLSamplerDescriptor()
        (sampler.minFilter, sampler.magFilter, sampler.mipFilter, sampler.maxAnisotropy) = (.linear, .linear, .linear, 16)
        // With tone mapping off, `true` gives the capture's own colours; `false` brightens them for a tone map.
        var made = UnlitMaterial(applyPostProcessToneMap: true)
        made.color = .init(tint: .white, texture: .init(texture, sampler: .init(sampler)))
        made.faceCulling = .none
        return made
    }

    // MARK: light

    /// Softboxes, where the camera sees them: x right, y up, z towards it. RealityKit has no such lights, so they are
    /// bright rectangles painted on the surroundings.
    private struct Softbox { var at: SIMD3<Float>; var width: Float; var height: Float; var power: Float; var tint: SIMD3<Float> = .one }
    private static let softboxes = [
        Softbox(at: [-1.6, 1.5, 1.1], width: 1.2, height: 1.6, power: 110, tint: [1, 0.985, 0.97]),
        Softbox(at: [1.9, 0.4, 0.9], width: 2, height: 2, power: 45, tint: [0.97, 0.985, 1]),
        Softbox(at: [0, 1.6, -0.4], width: 2, height: 0.25, power: 32),
        Softbox(at: [-0.9, 0.3, -1], width: 0.25, height: 1.6, power: 20),
        Softbox(at: [0.9, 0.3, -1], width: 0.25, height: 1.6, power: 20),
    ]

    private static func light(_ way: SIMD3<Float>) -> SIMD3<Float> {
        let height = (way.y + 1) / 2, low = SIMD3<Float>(0.015, 0.015, 0.016), middle = SIMD3<Float>(0.075, 0.075, 0.078), high = SIMD3<Float>(0.36, 0.365, 0.375)
        var color = height < 0.5 ? low + (middle - low) * height * 2 : middle + (high - middle) * (height - 0.5) * 2
        for box in softboxes {
            let facing = simd_normalize(box.at), toward = simd_dot(way, facing)
            guard toward > 0.01 else { continue }
            let point = way * (simd_length(box.at) / toward) - box.at
            let right = simd_normalize(simd_cross([0, 1, 0], facing)), up = simd_cross(facing, right)
            func edge(_ value: Float, _ half: Float) -> Float { min(1, max(0, (half - abs(value)) / 0.04 + 0.5)) }
            color += box.tint * 1.5 * box.power / (.pi * box.width * box.height) * edge(simd_dot(point, right), box.width / 2) * edge(simd_dot(point, up), box.height / 2)
        }
        return color
    }

    private static func surroundings(_ width: Int, _ color: (SIMD3<Float>) -> SIMD3<Float>) throws -> EnvironmentResource {
        let height = width / 2
        var pixels = [Float](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let around = (Float(x) + 0.5) / Float(width) * 2 * .pi - .pi, down = (Float(y) + 0.5) / Float(height) * .pi
                let value = color([sin(around) * sin(down), cos(down), -cos(around) * sin(down)]), at = (y * width + x) * 4
                (pixels[at], pixels[at + 1], pixels[at + 2]) = (value.x, value.y, value.z)
            }
        }
        let layout = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let provider = CGDataProvider(data: pixels.withUnsafeBytes { Data($0) } as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 32, bitsPerPixel: 128, bytesPerRow: width * 16, space: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
                                  bitmapInfo: layout, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { throw failed }
        return try EnvironmentResource(equirectangular: image)
    }

    // MARK: pictures

    /// Evenly spread numbers from 0 to 1, the same every time.
    private static func spread(_ index: Int, _ base: Int) -> Float {
        var (share, value, index): (Float, Float, Int) = (1, 0, index)
        while index > 0 { share /= Float(base); value += share * Float(index % base); index /= base }
        return value
    }

    /// Less than a pixel, another way each time.
    private static func shift(_ index: Int, _ width: Int, _ height: Int) -> SIMD2<Float> {
        (SIMD2(spread(index, 2), spread(index, 3)) - 0.5) * 2 / SIMD2(Float(width), Float(height))
    }

    private static func projection(_ window: SIMD4<Float>, shift: SIMD2<Float> = .zero) -> ProjectiveTransformCameraComponent {
        let (near, far): (Float, Float) = (0.05, 20), lens = ModelShot.View.lens
        let x = 2 / (window.z - window.x), y = 2 / (window.w - window.y)
        let right = -(window.x + window.z) / 2 * x + shift.x, up = -(window.y + window.w) / 2 * y + shift.y
        return .init(projectionMatrix: simd_float4x4(columns: ([lens * x, 0, 0, 0], [0, lens * y, 0, 0], [-right, -up, near / (far - near), -1], [0, 0, far * near / (far - near), 0])))
    }

    private func target(_ width: Int, _ height: Int) throws -> any MTLTexture {
        let shape = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        (shape.usage, shape.storageMode) = ([.renderTarget, .shaderRead, .shaderWrite], .shared)
        guard let texture = device.makeTexture(descriptor: shape) else { throw Self.failed }
        return texture
    }

    /// One pass, its values as they are.
    private func pass(_ renderer: RealityRenderer, _ texture: any MTLTexture) throws -> [Float] {
        let done = DispatchSemaphore(value: 0)
        try renderer.updateAndRender(deltaTime: 0, cameraOutput: try .init(.singleProjection(colorTexture: texture)), onComplete: { _ in done.signal() })
        guard done.wait(timeout: .now() + 120) == .success else { throw Self.failed }
        let count = texture.width * texture.height * 4
        var half = [UInt16](repeating: 0, count: count), full = [Float](repeating: 0, count: count)
        texture.getBytes(&half, bytesPerRow: texture.width * 8, from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        half.withUnsafeMutableBytes { from in
            full.withUnsafeMutableBytes { to in
                let (rows, columns) = (vImagePixelCount(texture.height), vImagePixelCount(texture.width * 4))
                var source = vImage_Buffer(data: from.baseAddress, height: rows, width: columns, rowBytes: texture.width * 8)
                var result = vImage_Buffer(data: to.baseAddress, height: rows, width: columns, rowBytes: texture.width * 16)
                vImageConvert_Planar16FtoPlanarF(&source, &result, 0)
            }
        }
        return full
    }

    /// The average of many passes, which gives smooth edges. One that comes back empty would only darken the picture,
    /// so each has to cover as much as the first.
    private func average(_ renderer: RealityRenderer, _ width: Int, _ height: Int, passes: Int, _ prepare: (Int) -> Void) throws -> Bitmap {
        let texture = try target(width, height)
        var sum = [Float](repeating: 0, count: width * height * 4), first: Float = 0
        for index in 1...passes {
            prepare(index)
            let values = try pass(renderer, texture)
            let covered = values.withUnsafeBufferPointer(Self.alpha)
            if index == 1 { first = covered }
            guard covered > 0, abs(covered / first - 1) < 0.05 else { throw Self.failed }
            var share = 1 / Float(passes)
            vDSP_vsma(values, 1, &share, sum, 1, &sum, 1, vDSP_Length(sum.count))
        }
        return Bitmap(width: width, height: height, pixels: sum)
    }

    private static func alpha(_ values: UnsafeBufferPointer<Float>) -> Float {
        var total: Float = 0
        vDSP_sve(values.baseAddress! + 3, 4, &total, vDSP_Length(values.count / 4))
        return total
    }

    private func photograph(_ shot: ModelShot, _ window: SIMD4<Float>, _ width: Int, _ height: Int) throws -> Bitmap {
        camera.transform = Transform(matrix: shot.view.camera)
        return try average(main, width, height, passes: 32) { index in
            camera.components.set(Self.projection(window, shift: Self.shift(index, width, height)))
        }
    }

    /// The soft shadow on the ground: many hard ones, each lit from another point of a softbox, averaged. A quarter of
    /// the size is enough. Returns how dark each pixel is.
    private func shadow(_ shot: ModelShot, _ window: SIMD4<Float>, _ width: Int, _ height: Int) throws -> [Float] {
        let (w, h) = ((width + 3) / 4, (height + 3) / 4)
        let unit = (window.z - window.x) / Float(width) * 4
        let window = SIMD4(window.x, window.w - Float(h) * unit, window.x + Float(w) * unit, window.w)
        floor.position = [0, shot.view.floor - 0.0002, 0]
        low.transform = Transform(matrix: shot.view.camera)
        // The same few places for the camera in both, so that at the device's edge only ground is compared with ground.
        func look(_ index: Int) { low.components.set(Self.projection(window, shift: Self.shift(index % 16 + 1, w, h))) }
        func light(_ x: Float, _ z: Float) { lamp.look(at: .zero, from: [-0.05 + (x - 0.5) * 0.6, 1.5, 0.12 + (z - 0.5) * 0.6], relativeTo: nil) }
        // Without a shadow, the ground is dark only where the device is in front of it.
        lamp.components.remove(DirectionalLightComponent.Shadow.self)
        let lit = try average(shade, w, h, passes: 16) { look($0); light(0.5, 0.5) }.pixels
        lamp.components.set(hard)
        let dark = try average(shade, w, h, passes: 192) { look($0); light(Self.spread($0, 2), Self.spread($0, 3)) }.pixels
        let full = stride(from: 1, to: lit.count, by: 4).reduce(Float(0)) { max($0, lit[$1]) }
        var found = [Float](repeating: -1, count: w * h)
        for index in found.indices where lit[index * 4 + 1] > 0.1 * full { found[index] = min(1, max(0, 1 - dark[index * 4 + 1] / lit[index * 4 + 1])) }
        // Goes on a little under the device, so that its coarse outline never shows.
        for _ in 0..<6 {
            let old = found
            for y in 0..<h {
                for x in 0..<w where old[y * w + x] < 0 {
                    var (sum, count): (Float, Float) = (0, 0)
                    for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] where (0..<w).contains(x + dx) && (0..<h).contains(y + dy) {
                        let value = old[(y + dy) * w + x + dx]
                        if value >= 0 { sum += value; count += 1 }
                    }
                    if count > 0 { found[y * w + x] = sum / count }
                }
            }
        }
        // The ground has no end, so the shadow fades out around the device, to nothing at the picture's edge.
        let box = shot.view.box, reach = Float(shot.room) / 4, faint: Float = 3 / 255
        let sides = ((box.x - window.x) / unit, (box.z - window.x) / unit), ends = ((window.w - box.w) / unit, (window.w - box.y) / unit)
        for y in 0..<h {
            for x in 0..<w {
                let far = min(1, hypotf(max(sides.0 - Float(x), 0, Float(x) - sides.1), max(ends.0 - Float(y), 0, Float(y) - ends.1)) / reach)
                found[y * w + x] = max(0, (max(0, found[y * w + x]) * (1 - far * far * (3 - 2 * far)) - faint) / (1 - faint))
            }
        }
        // Back to full size.
        var large = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            let v = min(max((Float(y) + 0.5) / 4 - 0.5, 0), Float(h - 1)), y0 = Int(v), y1 = min(y0 + 1, h - 1), down = v - Float(y0)
            for x in 0..<width {
                let u = min(max((Float(x) + 0.5) / 4 - 0.5, 0), Float(w - 1)), x0 = Int(u), x1 = min(x0 + 1, w - 1), along = u - Float(x0)
                let upper = found[y0 * w + x0] * (1 - along) + found[y0 * w + x1] * along, lower = found[y1 * w + x0] * (1 - along) + found[y1 * w + x1] * along
                large[y * width + x] = upper * (1 - down) + lower * down
            }
        }
        return large
    }

    /// The device over its shadow, as sRGB. RealityKit gives linear Display P3.
    private static func join(_ device: Bitmap, _ shadow: [Float]?, _ strength: Float) -> CGImage? {
        func shown(_ value: Float) -> Float { let value = min(1, max(0, value)); return value <= 0.0031308 ? value * 12.92 : 1.055 * powf(value, 1 / 2.4) - 0.055 }
        var bytes = [UInt8](repeating: 0, count: device.pixels.count)
        for index in 0..<device.width * device.height {
            let at = index * 4, alpha = min(1, device.pixels[at + 3]), dark = (shadow?[index] ?? 0) * strength
            if alpha > 0 {
                let (r, g, b) = (device.pixels[at] / alpha, device.pixels[at + 1] / alpha, device.pixels[at + 2] / alpha)
                let color = SIMD3(1.22494 * r - 0.22494 * g, -0.04206 * r + 1.04206 * g, -0.01964 * r - 0.07864 * g + 1.09828 * b)
                for part in 0..<3 { bytes[at + part] = UInt8(shown(color[part]) * alpha * 255 + 0.5) }
            }
            bytes[at + 3] = UInt8((alpha + dark * (1 - alpha)) * 255 + 0.5)
        }
        return CGDataProvider(data: Data(bytes) as CFData).flatMap {
            CGImage(width: device.width, height: device.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: device.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: .init(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
    }
}
