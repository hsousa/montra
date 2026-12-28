import CoreVideo
import Foundation
import MontraCore

/// The dots that show where a recording was tapped, or a finger dragged something: drawn afterwards, so that one take serves with and without.
/// They are blended into the video's own numbers, brightness and colour apart, so nothing else in a frame changes.
struct TapDots {
    /// In points: about a fingertip.
    static let size = 40.0
    /// In seconds. A tap by a UI test is too short to be seen, so the dot stays a little.
    static let grows = 0.12, stays = 0.18, fades = 0.25
    var taps: [RawManifest.Recording.Tap]
    var scale: Double

    /// How far a dot is there at a moment: 0 to 1, and its size.
    private func look(_ tap: RawManifest.Recording.Tap, _ time: Double) -> (strength: Double, size: Double)? {
        let gone = max(tap.to, tap.from + Self.stays)
        if time < tap.from - Self.grows || time > gone + Self.fades { return nil }
        if time < tap.from {
            let part = (time - tap.from + Self.grows) / Self.grows
            return (part, 1.35 - 0.35 * part)
        }
        guard time > gone else { return (1, 1) }
        let part = (time - gone) / Self.fades
        return (1 - part, 1 + 0.15 * part)
    }

    func shows(at time: Double) -> Bool { taps.contains { look($0, time) != nil } }

    func draw(on pixels: CVPixelBuffer, at time: Double) {
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        for tap in taps {
            guard let (strength, size) = look(tap, time) else { continue }
            let at = tap.place(at: time), radius = Self.size / 2 * scale * size, ring = 1.5 * scale
            // The middle grey shows on white, and the light ring on black.
            func coverage(_ x: Double, _ y: Double) -> (grey: Double, light: Double) {
                let distance = ((x - at.x) * (x - at.x) + (y - at.y) * (y - at.y)).squareRoot()
                func inside(_ edge: Double) -> Double { min(1, max(0, edge - distance + 0.5)) }
                return (inside(radius - ring) * 0.5 * strength, (inside(radius) - inside(radius - ring)) * 0.85 * strength)
            }
            for plane in 0..<min(2, CVPixelBufferGetPlaneCount(pixels)) {
                guard let base = CVPixelBufferGetBaseAddressOfPlane(pixels, plane)?.assumingMemoryBound(to: UInt8.self) else { continue }
                let (width, height, row) = (CVPixelBufferGetWidthOfPlane(pixels, plane), CVPixelBufferGetHeightOfPlane(pixels, plane), CVPixelBufferGetBytesPerRowOfPlane(pixels, plane))
                // The colours have half the size of the brightness, and two numbers each.
                let step = plane == 0 ? 1.0 : 2.0, reach = radius + 2
                let rows = max(0, Int((at.y - reach) / step))..<max(max(0, Int((at.y - reach) / step)), min(height, Int((at.y + reach) / step) + 1))
                let columns = max(0, Int((at.x - reach) / step))..<max(max(0, Int((at.x - reach) / step)), min(width, Int((at.x + reach) / step) + 1))
                for y in rows {
                    for x in columns {
                        let (grey, light) = coverage((Double(x) + 0.5) * step, (Double(y) + 0.5) * step)
                        guard grey + light > 0 else { continue }
                        func blend(_ index: Int, _ dark: Double, _ bright: Double) {
                            let old = Double(base[y * row + index])
                            base[y * row + index] = UInt8(max(0, min(255, old * (1 - grey - light) + dark * grey + bright * light)).rounded())
                        }
                        if plane == 0 { blend(x, 110, 235) } else { blend(x * 2, 128, 128); blend(x * 2 + 1, 128, 128) }
                    }
                }
            }
        }
    }
}
