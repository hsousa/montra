import CoreGraphics
import Foundation
import MontraCore
import simd

/// 3D device models by name: `<name>.glb`, and beside it `<name>.json`, which says what its parts are. They are looked
/// for where frames are: the app's `screenshots/models`, then the ones added on this Mac, then montra's own.
public struct ModelLibrary: Sendable {
    public struct Entry: Encodable, Sendable {
        public var name: String
        public var finishes: [String]
        /// To be shown wherever its pictures are published.
        public var credit: String?
        /// False when montra only describes the model, because its terms don't let montra bring it.
        public var isHere: Bool
        /// Where to get it.
        public var source: String?
    }
    public var root: URL
    public var bundled: URL?
    public var project: URL?
    public init(root: URL, bundled: URL? = nil) { (self.root, self.bundled) = (root, bundled) }
    private var folders: [URL] { [project, root, bundled].compactMap { $0 } }

    public func with(_ project: Project) -> ModelLibrary {
        var library = self
        library.project = project.screenshots.appending(path: "models")
        return library
    }

    public static func standard() -> ModelLibrary {
        let added = ProcessInfo.processInfo.environment["MONTRA_MODELS"].map { URL(filePath: $0, directoryHint: .isDirectory) }
        return ModelLibrary(root: added ?? URL.applicationSupportDirectory.appending(path: "montra/models"),
                            bundled: Bundle.main.executableURL.flatMap { FrameLibrary.bundled(with: $0, "models") })
    }

    private func find(_ file: String) -> URL? {
        folders.map { $0.appending(path: file) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The model a description is of: the one beside it. Another of that name has parts of its own.
    private func model(_ name: String) -> URL? {
        let beside = find(name + ".json")?.deletingPathExtension().appendingPathExtension("glb")
        return beside.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } ?? find(name + ".glb")
    }

    public func names() -> [String] {
        let files = folders.flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? [] }
        return Set(files.filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.map { String($0.dropLast(5)) }).sorted()
    }

    public func list() throws -> [Entry] {
        try names().map { name in
            let about = try about(name, ("", "")).about
            return Entry(name: name, finishes: about.finishes.keys.sorted(), credit: about.credit, isHere: model(name) != nil, source: about.source)
        }
    }

    /// Copies a model in. Its description is taken from beside it, unless there is one of that name already.
    public func add(_ file: URL, as name: String?) throws -> Entry {
        let name = name ?? FrameLibrary.name(of: file), beside = file.deletingPathExtension().appendingPathExtension("json")
        guard let data = try? Data(contentsOf: file) else { throw MontraError(.missing, "no such file", file: file.path, fix: "Give a .glb file.") }
        let own = try? Data(contentsOf: beside)
        guard own != nil || find(name + ".json") != nil else {
            throw MontraError(.missing, "nothing says what the parts of \"\(name)\" are", file: beside.path,
                              fix: "Name it as one of these with --as: \(names().joined(separator: ", ")). Or write that file; docs/guide.md says how.")
        }
        if own == nil, let ours = model(name), ours.deletingLastPathComponent().standardizedFileURL != root.standardizedFileURL {
            throw MontraError(.badConfig, "there is a model \"\(name)\" already, and its description is of that one", file: ours.path,
                              fix: "Use that one, or write a description of yours beside it, as \(beside.lastPathComponent).")
        }
        let about = try own.map { try Strict.decode(ModelAbout.self, from: $0, file: beside.path) } ?? self.about(name, ("", "")).about
        _ = try Model(data, about, name: name)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try data.write(to: root.appending(path: name + ".glb"), options: .atomic)
        try own?.write(to: root.appending(path: name + ".json"), options: .atomic)
        return Entry(name: name, finishes: about.finishes.keys.sorted(), credit: about.credit, isHere: true, source: about.source)
    }

    fileprivate func about(_ name: String, _ place: (file: String, field: String)) throws -> (about: ModelAbout, data: Data) {
        guard let file = find(name + ".json"), let data = try? Data(contentsOf: file) else {
            throw MontraError(.missing, "no 3D model \"\(name)\"", file: place.file, field: place.field, fix: "Use one that `montra models list` shows, or put your own in screenshots/models/.")
        }
        return (try Strict.decode(ModelAbout.self, from: data, file: file.path), data)
    }

    func load(_ name: String, at place: (file: String, field: String)) throws -> Model {
        let (about, words) = try about(name, place)
        guard let file = model(name), let data = try? Data(contentsOf: file) else {
            let from = about.source.map { "Download it as .glb from \($0), then run" } ?? "Run"
            throw MontraError(.missing, "the 3D model \"\(name)\" isn't on this Mac, only its description", file: place.file, field: place.field,
                              fix: "\(from) `montra models add <file.glb> --as \(name)`.")
        }
        try LFS.check(file, as: file.path, field: "\(place.file): \(place.field)")
        var model = try Model(data, about, name: name)
        model.fingerprint = Fingerprint.of(data) + Fingerprint.of(words)
        return model
    }
}

/// `<name>.json`: what the parts of a model are, by the names of the materials in its GLB.
struct ModelAbout: Codable {
    /// What a part looks like. What it leaves out comes from the finish, then from the GLB.
    struct Surface: Codable {
        /// Takes the colour, and what else the finish says, for this role.
        var role: String?
        var color: Paint?
        var metallic: Double?
        var roughness: Double?
        /// How much light the surface reflects head-on; 0 for a black that stays black.
        var specular: Double?
        /// Times the finish's colour.
        var shade: Double?
    }
    /// A way the device can stand, for one screen.
    struct Pose: Codable {
        /// The material the capture goes on.
        var screen: String
        /// Seconds into the model's animation.
        var time: Double?
        /// Degrees around the upright axis that bring this screen to the front.
        var facing: Double?
    }
    var credit: String?
    var source: String?
    /// The finish of a layer that names none.
    var finish: String
    /// Name, then role.
    var finishes: [String: [String: Surface]]
    var poses: [Pose]
    var materials: [String: Surface]
    /// Materials whose parts aren't drawn, and names of nodes.
    var hide: [String]?
}

/// A model read from a GLB, in the poses its description gives.
struct Model {
    struct Part { var material: String; var positions: [SIMD3<Float>]; var normals: [SIMD3<Float>]; var indices: [UInt32] }
    struct Stand {
        var parts: [Part]
        var screen: String
        /// Around the screen: left, bottom, right, top, with the device facing the camera.
        var glass: SIMD4<Float>
        var shape: Double { Double((glass.z - glass.x) / (glass.w - glass.y)) }
    }
    var about: ModelAbout
    var stands: [Stand] = []
    /// The GLB's own colour, metallic and roughness.
    var plain: [String: (color: SIMD3<Float>, metallic: Double, roughness: Double)] = [:]
    var fingerprint = ""

    init(_ data: Data, _ about: ModelAbout, name: String) throws {
        self.about = about
        func bad(_ message: String) -> MontraError {
            MontraError(.badConfig, "the 3D model \"\(name)\": \(message)", fix: "Correct its .json, or export the .glb again without compression.")
        }
        guard about.finishes[about.finish] != nil else { throw bad("no finish \"\(about.finish)\"") }
        guard let glb = GLB(data) else { throw bad("not a GLB montra can read") }
        plain = glb.plain
        for pose in about.poses {
            guard var parts = glb.parts(at: pose.time.map { Float($0) }, hiding: Set(about.hide ?? [])) else { throw bad("not a GLB montra can read") }
            let turn = simd_quatf(angle: Float(pose.facing ?? 0) * .pi / 180, axis: [0, 1, 0])
            var low = SIMD3<Float>(repeating: .infinity), high = -low
            for index in parts.indices {
                parts[index].positions = parts[index].positions.map(turn.act)
                parts[index].normals = parts[index].normals.map { simd_length($0) > 0 ? simd_normalize(turn.act($0)) : [0, 0, 1] }
                for point in parts[index].positions { (low, high) = (simd_min(low, point), simd_max(high, point)) }
            }
            // The studio is made for a device of this height, whatever units the model is in.
            let size = high - low, scale = 0.16 / max(size.x, size.y, size.z), middle = (low + high) / 2
            var glass = SIMD4<Float>(.infinity, .infinity, -.infinity, -.infinity)
            for index in parts.indices {
                parts[index].positions = parts[index].positions.map { ($0 - middle) * scale }
                guard parts[index].material == pose.screen else { continue }
                for point in parts[index].positions { glass = [min(glass.x, point.x), min(glass.y, point.y), max(glass.z, point.x), max(glass.w, point.y)] }
            }
            guard glass.z > glass.x, glass.w > glass.y else { throw bad("no part with the screen's material, \"\(pose.screen)\"") }
            stands.append(Stand(parts: parts, screen: pose.screen, glass: glass))
        }
        guard !stands.isEmpty else { throw bad("no poses") }
    }

    /// The pose whose screen has a capture's shape.
    func stand(for size: [Int]) -> Stand? {
        stands.first { abs($0.shape / (Double(size[0]) / Double(size[1])) - 1) < 0.02 }
    }

    func surface(_ material: String, finish: String, color: Paint?) -> (color: SIMD3<Float>, metallic: Float, roughness: Float, specular: Float) {
        let own = about.materials[material] ?? .init(), base = own.role.flatMap { about.finishes[finish]?[$0] }, plain = plain[material]
        let paint = own.color ?? (own.role == nil ? nil : color ?? base?.color)
        let rgb = paint.map { SIMD3(Float($0.red), Float($0.green), Float($0.blue)) } ?? plain?.color ?? .zero
        return (rgb * Float(own.shade ?? 1), Float(own.metallic ?? base?.metallic ?? plain?.metallic ?? 0), Float(own.roughness ?? base?.roughness ?? plain?.roughness ?? 0.5),
                Float(own.specular ?? base?.specular ?? 0.5))
    }
}

/// The parts of glTF that device models use: meshes, a tree of nodes, one animation, skins. Not textures: at the size
/// of a slide they only add noise.
struct GLB {
    private struct Root: Decodable {
        var accessors: [Accessor], bufferViews: [View], materials: [Material]?, meshes: [Mesh], nodes: [Node], skins: [Skin]?, animations: [Animation]?
    }
    private struct Accessor: Decodable { var bufferView: Int?, byteOffset: Int?, componentType: Int, count: Int, type: String }
    private struct View: Decodable { var byteOffset: Int?, byteLength: Int, byteStride: Int? }
    private struct Material: Decodable {
        struct Metal: Decodable { var baseColorFactor: [Float]?, metallicFactor: Double?, roughnessFactor: Double? }
        var name: String?, pbrMetallicRoughness: Metal?
    }
    private struct Mesh: Decodable { struct Piece: Decodable { var attributes: [String: Int], indices: Int?, material: Int?, mode: Int? }; var primitives: [Piece] }
    private struct Node: Decodable { var name: String?, mesh: Int?, skin: Int?, children: [Int]?, matrix: [Float]?, translation: [Float]?, rotation: [Float]?, scale: [Float]? }
    private struct Skin: Decodable { var joints: [Int], inverseBindMatrices: Int? }
    private struct Animation: Decodable {
        struct Channel: Decodable { struct Target: Decodable { var node: Int?, path: String }; var sampler: Int, target: Target }
        struct Sampler: Decodable { var input: Int, output: Int, interpolation: String? }
        var channels: [Channel], samplers: [Sampler]
    }

    private var root: Root
    private var bytes: Data

    init?(_ data: Data) {
        let data = Data(data)
        func word(_ at: Int) -> Int { Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt32.self) }) }
        guard data.count > 28, word(0) == 0x4654_6C67, case let length = word(12), 20 + length + 8 <= data.count,
              let root = try? JSONDecoder().decode(Root.self, from: data.subdata(in: 20..<20 + length)) else { return nil }
        self.root = root
        bytes = data.subdata(in: 28 + length..<data.count)
    }

    var plain: [String: (color: SIMD3<Float>, metallic: Double, roughness: Double)] {
        var found: [String: (color: SIMD3<Float>, metallic: Double, roughness: Double)] = [:]
        for material in root.materials ?? [] {
            let metal = material.pbrMetallicRoughness, color = metal?.baseColorFactor ?? [1, 1, 1, 1]
            func shown(_ value: Float) -> Float { value <= 0.0031308 ? value * 12.92 : 1.055 * powf(value, 1 / 2.4) - 0.055 }
            found[material.name ?? ""] = (color.count < 3 ? .one : [shown(color[0]), shown(color[1]), shown(color[2])], metal?.metallicFactor ?? 1, metal?.roughnessFactor ?? 1)
        }
        return found
    }

    /// An accessor's numbers, one row per element; nil when they aren't there or are compressed.
    private func numbers(_ index: Int) -> [[Float]]? {
        guard root.accessors.indices.contains(index), case let accessor = root.accessors[index], let view = accessor.bufferView, root.bufferViews.indices.contains(view),
              let width = ["SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4, "MAT4": 16][accessor.type],
              let size = [5120: 1, 5121: 1, 5122: 2, 5123: 2, 5125: 4, 5126: 4][accessor.componentType] else { return nil }
        let start = (root.bufferViews[view].byteOffset ?? 0) + (accessor.byteOffset ?? 0), stride = root.bufferViews[view].byteStride ?? width * size
        guard accessor.count > 0, start >= 0, stride > 0, start + (accessor.count - 1) * stride + width * size <= bytes.count else { return nil }
        return bytes.withUnsafeBytes { raw in
            (0..<accessor.count).map { row in
                (0..<width).map { column in
                    let at = start + row * stride + column * size
                    return switch accessor.componentType {
                    case 5120: Float(raw.loadUnaligned(fromByteOffset: at, as: Int8.self))
                    case 5121: Float(raw[at])
                    case 5122: Float(raw.loadUnaligned(fromByteOffset: at, as: Int16.self))
                    case 5123: Float(raw.loadUnaligned(fromByteOffset: at, as: UInt16.self))
                    case 5125: Float(raw.loadUnaligned(fromByteOffset: at, as: UInt32.self))
                    default: raw.loadUnaligned(fromByteOffset: at, as: Float.self)
                    }
                }
            }
        }
    }

    private static func matrix(_ values: [Float]) -> simd_float4x4 {
        simd_float4x4(columns: (SIMD4(values[0..<4]), SIMD4(values[4..<8]), SIMD4(values[8..<12]), SIMD4(values[12..<16])))
    }

    /// Everything the model draws, where it is at that moment of its animation.
    func parts(at time: Float?, hiding: Set<String>) -> [Model.Part]? {
        var nodes = root.nodes
        if let time, let animation = root.animations?.first {
            for channel in animation.channels {
                guard let node = channel.target.node, nodes.indices.contains(node), animation.samplers.indices.contains(channel.sampler) else { continue }
                let sampler = animation.samplers[channel.sampler]
                guard sampler.interpolation != "CUBICSPLINE", let times = numbers(sampler.input)?.map({ $0[0] }), let values = numbers(sampler.output), times.count == values.count else { return nil }
                let next = times.firstIndex { $0 > time } ?? times.count, before = max(next - 1, 0), after = min(next, times.count - 1)
                let share = after == before || sampler.interpolation == "STEP" ? 0 : (time - times[before]) / (times[after] - times[before])
                let (from, to) = (values[before], values[after])
                switch channel.target.path {
                case "rotation": nodes[node].rotation = simd_slerp(simd_quatf(vector: SIMD4(from)), simd_quatf(vector: SIMD4(to)), share).vector.values
                case "translation": nodes[node].translation = zip(from, to).map { $0 + ($1 - $0) * share }
                case "scale": nodes[node].scale = zip(from, to).map { $0 + ($1 - $0) * share }
                default: break
                }
            }
        }
        var world = [simd_float4x4?](repeating: nil, count: nodes.count)
        func place(_ index: Int, _ parent: simd_float4x4, _ depth: Int) {
            guard nodes.indices.contains(index), depth < 100 else { return }
            let node = nodes[index]
            var local = matrix_identity_float4x4
            if let values = node.matrix, values.count == 16 { local = Self.matrix(values) } else {
                let move = node.translation ?? [0, 0, 0], scale = node.scale ?? [1, 1, 1]
                local = simd_float4x4(simd_quatf(vector: SIMD4(node.rotation ?? [0, 0, 0, 1])))
                for column in 0..<3 { local[column] *= scale[column] }
                local[3] = [move[0], move[1], move[2], 1]
            }
            world[index] = parent * local
            for child in node.children ?? [] { place(child, parent * local, depth + 1) }
        }
        let children = Set(nodes.flatMap { $0.children ?? [] })
        for index in nodes.indices where !children.contains(index) { place(index, matrix_identity_float4x4, 0) }

        var parts: [Model.Part] = []
        for (index, node) in nodes.enumerated() {
            guard let mesh = node.mesh, root.meshes.indices.contains(mesh), let own = world[index], !hiding.contains(node.name ?? "") else { continue }
            var bones: [simd_float4x4] = []
            if let skin = node.skin, let skins = root.skins, skins.indices.contains(skin) {
                let binds = skins[skin].inverseBindMatrices.flatMap(numbers)?.map(Self.matrix)
                bones = skins[skin].joints.enumerated().map { (world.indices.contains($1) ? world[$1] ?? matrix_identity_float4x4 : matrix_identity_float4x4) * (binds?[$0] ?? matrix_identity_float4x4) }
            }
            for piece in root.meshes[mesh].primitives where piece.mode ?? 4 == 4 {
                let material = piece.material.flatMap { root.materials?[$0].name } ?? ""
                guard !hiding.contains(material) else { continue }
                guard let positions = piece.attributes["POSITION"].flatMap(numbers), let normals = piece.attributes["NORMAL"].flatMap(numbers), positions.count == normals.count else { return nil }
                let joints = piece.attributes["JOINTS_0"].flatMap(numbers), weights = piece.attributes["WEIGHTS_0"].flatMap(numbers)
                var part = Model.Part(material: material, positions: [], normals: [], indices: [])
                for vertex in positions.indices {
                    var matrix = own
                    if !bones.isEmpty, let joints, let weights {
                        // A skinned part follows its bones only, not its own node.
                        matrix = simd_float4x4()
                        let total = weights[vertex].reduce(0, +)
                        for (joint, weight) in zip(joints[vertex], weights[vertex]) where weight > 0 && Int(joint) < bones.count { matrix += bones[Int(joint)] * (weight / total) }
                    }
                    let (p, n) = (positions[vertex], normals[vertex])
                    let at = matrix * SIMD4(p[0], p[1], p[2], 1), way = matrix * SIMD4(n[0], n[1], n[2], 0)
                    part.positions.append([at.x, at.y, at.z])
                    part.normals.append([way.x, way.y, way.z])
                }
                if let indices = piece.indices {
                    guard let list = numbers(indices) else { return nil }
                    part.indices = list.map { UInt32($0[0]) }
                    guard part.indices.allSatisfy({ $0 < positions.count }) else { return nil }
                } else { part.indices = positions.indices.map(UInt32.init) }
                parts.append(part)
            }
        }
        return parts
    }
}

private extension SIMD4<Float> { var values: [Float] { [x, y, z, w] } }

/// Finds and keeps the models one run uses.
final class Models {
    let library: ModelLibrary
    private var kept: [String: Model] = [:], fronts: [String: ModelShot.Front] = [:]
    init(_ library: ModelLibrary) { self.library = library }

    /// How a model of that name looks from the front, in that pose.
    func front(_ name: String, _ stand: Model.Stand) -> ModelShot.Front {
        let key = "\(name) \(stand.screen) \(stand.glass)"
        let front = fronts[key] ?? ModelShot.Front(stand)
        fronts[key] = front
        return front
    }

    /// The model, and the way it stands for a capture of this size. Nil sizes are for before there are captures.
    func get(_ layer: Layer, for size: [Int]?, file: String, field: String) throws -> (model: Model, stand: Model.Stand) {
        let name = layer.model!
        let model = try kept[name] ?? library.load(name, at: (file, "\(field).model"))
        kept[name] = model
        if let finish = layer.finish, model.about.finishes[finish] == nil {
            throw MontraError(.badConfig, "\"\(name)\" has no finish \"\(finish)\"", file: file, field: "\(field).finish",
                              fix: "Use one of: \(model.about.finishes.keys.sorted().joined(separator: ", ")). Or give any colour with \"fill\".")
        }
        guard let size else { return (model, model.stands[0]) }
        guard let stand = model.stand(for: size) else {
            let shapes = model.stands.map { String(format: "%.3f", $0.shape) }.joined(separator: " or ")
            throw MontraError(.badConfig, "the screen of \"\(name)\" is \(shapes) times as wide as it is high, and the capture is \(size[0])x\(size[1])", file: file, field: "\(field).model",
                              fix: "Use a capture of the device the model is of.")
        }
        return (model, stand)
    }
}
