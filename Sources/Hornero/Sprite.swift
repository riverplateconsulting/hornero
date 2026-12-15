import AppKit

enum SpriteState: String, CaseIterable {
    case appear, listening, thinking, done, error
}

/// Turns the text grids in SpriteData.swift into crisp images, and picks frames per state.
final class SpriteRenderer {
    static let shared = SpriteRenderer()

    private var cache: [String: CGImage] = [:]
    private var haloCache: [String: CGImage] = [:]

    func frameCount(_ s: SpriteState) -> Int { SpriteSheet.frames[s.rawValue]?.count ?? 0 }

    func image(_ s: SpriteState, _ i: Int) -> CGImage? {
        let key = "\(s.rawValue)#\(i)"
        if let c = cache[key] { return c }
        guard let rows = SpriteSheet.frames[s.rawValue], !rows.isEmpty else { return nil }
        let img = Self.makeImage(rows[i % rows.count], halo: false)
        cache[key] = img
        return img
    }

    /// The silhouette grown by one sprite pixel, in card colour: a paper rim that keeps
    /// the dark outline readable over dark apps.
    func halo(_ s: SpriteState, _ i: Int) -> CGImage? {
        let key = "\(s.rawValue)#\(i)"
        if let c = haloCache[key] { return c }
        guard let rows = SpriteSheet.frames[s.rawValue], !rows.isEmpty else { return nil }
        let img = Self.makeImage(rows[i % rows.count], halo: true)
        haloCache[key] = img
        return img
    }

    static func makeImage(_ rows: [String], halo: Bool) -> CGImage? {
        let w = SpriteSheet.width, h = SpriteSheet.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let grid = rows.map { Array($0) }
        func filled(_ x: Int, _ y: Int) -> Bool {
            guard y >= 0, y < h, x >= 0, x < grid[y].count else { return false }
            return grid[y][x] != "."
        }
        for y in 0..<h {
            for x in 0..<w {
                let o = (y * w + x) * 4
                if halo {
                    var on = filled(x, y)
                    if !on {
                        for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (-1, -1), (1, -1), (-1, 1)] where filled(x + dx, y + dy) {
                            on = true
                            break
                        }
                    }
                    if on { px[o] = 0xFF; px[o + 1] = 0xFD; px[o + 2] = 0xF8; px[o + 3] = 0xFF }
                } else {
                    guard x < grid[y].count else { continue }
                    let ch = grid[y][x]
                    guard ch != ".", let c = SpriteSheet.palette[ch] else { continue }
                    px[o] = UInt8((c >> 16) & 0xFF); px[o + 1] = UInt8((c >> 8) & 0xFF); px[o + 2] = UInt8(c & 0xFF); px[o + 3] = 0xFF
                }
            }
        }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let prov = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: cs,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: prov, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Which frame to show for a state at a 10 fps tick, given the microphone level (0...1).
    func frameIndex(_ s: SpriteState, tick: Int, level: Float) -> Int {
        switch s {
        case .appear:
            return min(tick, frameCount(.appear) - 1)
        case .listening:
            // 0 idle, 1 blink, 2 bob, 3 beak open (singing along when he is loud)
            if level > 0.45 { return tick % 2 == 0 ? 3 : 2 }
            if level > 0.15 { return (tick / 2) % 2 == 0 ? 2 : 0 }
            return tick % 32 == 31 ? 1 : 0
        case .thinking:
            let seq = [0, 0, 0, 1, 0, 2, 2, 2]
            return seq[tick % seq.count]
        case .done:
            let seq = [0, 1, 2, 3]
            return tick < seq.count ? seq[tick] : (tick % 14 == 13 ? 2 : 3)
        case .error:
            return (tick / 8) % 2
        }
    }

    /// Menu bar icon: the listening bird as a template silhouette.
    func templateIcon(pointSize: CGFloat = 18) -> NSImage {
        let rows = SpriteSheet.frames["listening"]![0]
        // crop to the bird's bounding box
        var minX = Int.max, maxX = 0, minY = Int.max, maxY = 0
        for (y, r) in rows.enumerated() { for (x, c) in r.enumerated() where c != "." {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        } }
        let bw = maxX - minX + 1, bh = maxY - minY + 1
        let scale = 1.0
        let img = NSImage(size: NSSize(width: CGFloat(bw) * scale * pointSize / CGFloat(bh), height: pointSize))
        img.lockFocus()
        let px = pointSize / CGFloat(bh)
        // one path for the whole silhouette, so there are no seams between pixels
        let path = NSBezierPath()
        for (y, r) in rows.enumerated() { for (x, c) in r.enumerated() where c != "." {
            // keep the eye as a hole so the silhouette still reads as a bird
            if c == "e" || c == "h" { continue }
            path.append(NSBezierPath(rect: NSRect(x: CGFloat(x - minX) * px, y: CGFloat(maxY - y) * px, width: px, height: px).insetBy(dx: -0.01, dy: -0.01)))
        } }
        path.windingRule = .nonZero
        NSColor.black.setFill()
        path.fill()
        img.unlockFocus()
        img.isTemplate = true
        return img
    }
}
