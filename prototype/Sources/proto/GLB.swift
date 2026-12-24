import Foundation
import RealityKit
import simd

/// Reads a GLB straight into RealityKit meshes: one part per primitive, tagged with its material name.
struct GLB {
  struct Part { var material: String; var positions: [SIMD3<Float>]; var normals: [SIMD3<Float>]; var indices: [UInt32] }
  var parts: [Part] = []

  init(url: URL) throws {
    let d = try Data(contentsOf: url)
    func u32(_ o: Int) -> Int { Int(d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: UInt32.self) }) }
    guard d.count > 20, u32(0) == 0x46546C67 else { throw Failure("not a GLB: \(url.path)") }
    let jsonLen = u32(12)
    let g = try JSONSerialization.jsonObject(with: d.subdata(in: 20..<20 + jsonLen)) as! [String: Any]
    let bin = 20 + jsonLen + 8
    let views = g["bufferViews"] as! [[String: Any]], accs = g["accessors"] as! [[String: Any]]
    let mats = g["materials"] as! [[String: Any]], meshes = g["meshes"] as! [[String: Any]]

    func layout(_ i: Int, _ size: Int) -> (start: Int, stride: Int, count: Int) {
      let a = accs[i], v = views[a["bufferView"] as! Int]
      return (bin + (v["byteOffset"] as? Int ?? 0) + (a["byteOffset"] as? Int ?? 0), v["byteStride"] as? Int ?? size, a["count"] as! Int)
    }
    func vec3(_ i: Int) -> [SIMD3<Float>] {
      let l = layout(i, 12)
      return d.withUnsafeBytes { p in (0..<l.count).map { k in
        let o = l.start + k * l.stride
        return SIMD3(p.loadUnaligned(fromByteOffset: o, as: Float.self), p.loadUnaligned(fromByteOffset: o + 4, as: Float.self), p.loadUnaligned(fromByteOffset: o + 8, as: Float.self))
      } }
    }
    func ints(_ i: Int) -> [UInt32] {
      let type = accs[i]["componentType"] as! Int, size = type == 5125 ? 4 : type == 5123 ? 2 : 1
      let l = layout(i, size)
      return d.withUnsafeBytes { p in (0..<l.count).map { k in
        let o = l.start + k * l.stride
        return size == 4 ? p.loadUnaligned(fromByteOffset: o, as: UInt32.self) : size == 2 ? UInt32(p.loadUnaligned(fromByteOffset: o, as: UInt16.self)) : UInt32(p[o])
      } }
    }
    for n in g["nodes"] as! [[String: Any]] {
      guard let m = n["mesh"] as? Int else { continue }
      func f(_ k: String, _ def: [Double]) -> [Float] { ((n[k] as? [NSNumber])?.map(\.doubleValue) ?? def).map(Float.init) }
      let t = f("translation", [0, 0, 0]), r = f("rotation", [0, 0, 0, 1]), s = f("scale", [1, 1, 1])
      let q = simd_quatf(ix: r[0], iy: r[1], iz: r[2], r: r[3])
      let S = SIMD3(s[0], s[1], s[2]), T = SIMD3(t[0], t[1], t[2])
      // The model's front faces -Z in glTF space; turn it to +Z, towards the camera.
      let flip = simd_quatf(angle: .pi, axis: [0, 1, 0])
      for p in meshes[m]["primitives"] as! [[String: Any]] {
        let at = p["attributes"] as! [String: Int]
        parts.append(Part(material: mats[p["material"] as! Int]["name"] as! String,
          positions: vec3(at["POSITION"]!).map { flip.act(q.act($0 * S) + T) },
          normals: vec3(at["NORMAL"]!).map { simd_normalize(flip.act(q.act($0 / S))) },
          indices: ints(p["indices"] as! Int)))
      }
    }
  }
}

struct Failure: Error, CustomStringConvertible { var description: String; init(_ s: String) { description = s } }
