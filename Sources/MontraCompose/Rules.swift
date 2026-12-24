import MontraCore

/// Rules a set can switch on, measured from the layout report. Distances are in the slide's pixels.
struct Rules: Codable {
    /// A device that is whole on the slide keeps this far from every edge.
    var edge: Double?
    /// A device that is cut by an edge has at least this much of it outside.
    var bleed: Double?
    /// Copy keeps this far from every device, capture and image, unless it is meant to overlap.
    var copyGap: Double?

    /// What breaks them, as the layer's path, what is wrong, and how to fix it.
    func broken(_ layers: [Layout.Layer], canvas: [Int], overlapping: Set<String>) -> [(path: String, message: String, fix: String)] {
        var found: [(path: String, message: String, fix: String)] = []
        let (width, height) = (Double(canvas[0]), Double(canvas[1]))
        func pixels(_ value: Double) -> String { "\(Int(value.rounded(.up))) px" }
        for layer in layers where layer.type == Layer.Kind.device.rawValue {
            let box = layer.box
            // How far inside each edge it is; less than zero is outside.
            let inside = [("left", box.x), ("top", box.y), ("right", width - box.x - box.width), ("bottom", height - box.y - box.height)]
            for (side, distance) in inside {
                if distance >= 0, let edge, distance < edge {
                    found.append((layer.path, "the device almost touches the \(side) edge: \(Int(distance)) px away, and the rule is \(Int(edge))",
                                  "Move it in by \(pixels(edge - distance)), or well past the edge."))
                } else if distance < 0, let bleed, -distance < bleed {
                    found.append((layer.path, "the device is barely cut by the \(side) edge: \(pixels(-distance)) outside, and the rule is \(Int(bleed))",
                                  "Move it out by \(pixels(bleed + distance)), or back inside."))
                }
            }
        }
        if let copyGap {
            let pictures = layers.filter { $0.text == nil }
            for text in layers where text.text != nil && !overlapping.contains(text.path) {
                for other in pictures where !text.box.overlaps(other.box) { // An overlap is reported anyway.
                    let gap = text.box.distance(to: other.box)
                    if gap < copyGap {
                        found.append((text.path, "the text is \(Int(gap)) px from \(other.path) (\(other.shows)), and the rule is \(Int(copyGap))",
                                      "Move them apart by \(pixels(copyGap - gap))."))
                    }
                }
            }
        }
        return found
    }
}
