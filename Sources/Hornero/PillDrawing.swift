import AppKit

enum PillPhase: Equatable {
    case appear, listening, thinking, done, error, notice
}

/// Everything the pill shows at one moment. The live panel and the PNG render mode draw the same model.
struct PillModel: Equatable {
    var phase: PillPhase = .listening
    var settled = ""
    var fresh = ""
    var level: Float = 0
    var locked = false
    var message: String? = nil
    var words = 0
    var tick = 0
    var keyName = "right ⌥"

    var spriteState: SpriteState {
        switch phase {
        case .appear: return .appear
        case .listening: return .listening
        case .thinking: return .thinking
        case .done: return .done
        case .error: return .error
        case .notice: return .listening
        }
    }

    var hasText: Bool { !(settled.isEmpty && fresh.isEmpty) }
    var isCompact: Bool { phase == .done || phase == .error || phase == .notice }
}

enum PillLayout {
    static let side: CGFloat = 26        // transparent margin left/right (shadow room)
    static let bottom: CGFloat = 22      // transparent margin under the pill
    static let headroom: CGFloat = 78    // room above the pill for the perched bird and "+N"
    static let wide: CGFloat = 480
    static let narrow: CGFloat = 390
    static let pad: CGFloat = 18
    static let footer: CGFloat = 40
    static let maxText: CGFloat = 264
    static let spritePx: CGFloat = 2     // points per sprite pixel (4 device pixels on Retina)
    static let textFont = Theme.inter(15.5)
    static let lineHeight: CGFloat = 22

    static func pillSize(_ m: PillModel) -> CGSize {
        if m.isCompact {
            let w = compactWidth
            let textH = textHeight(message(m), width: compactTextWidth, font: Theme.inter(14, .medium), max: 3 * 20)
            return CGSize(width: w, height: max(54, textH + 2 * 17))
        }
        let w = (m.hasText || m.locked) ? wide : narrow
        let th = m.hasText ? textHeight(attributed(m), width: w - 2 * pad) : lineHeight
        return CGSize(width: w, height: pad + min(th, maxText) + footer)
    }

    static let compactWidth: CGFloat = 440
    /// message column: after the mark on the left, clear of the bird perched on the right
    static let compactTextWidth: CGFloat = compactWidth - (pad + 2 + 28) - pad - 70

    static func windowSize(_ m: PillModel) -> CGSize {
        let p = pillSize(m)
        return CGSize(width: max(p.width, wide) + 2 * side, height: p.height + headroom + bottom)
    }

    static func message(_ m: PillModel) -> String {
        switch m.phase {
        case .done: return m.message ?? "Typed it in."
        default: return m.message ?? ""
        }
    }

    static func paragraph() -> NSMutableParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = lineHeight
        p.maximumLineHeight = lineHeight
        p.paragraphSpacing = 0
        return p
    }

    static func attributed(_ m: PillModel) -> NSAttributedString {
        let s = NSMutableAttributedString()
        let p = paragraph()
        s.append(NSAttributedString(string: m.settled, attributes: [.font: textFont, .foregroundColor: Theme.ink, .paragraphStyle: p]))
        if !m.fresh.isEmpty {
            let sep = (m.settled.isEmpty || m.settled.hasSuffix("\n")) ? "" : " "
            s.append(NSAttributedString(string: sep + m.fresh, attributes: [.font: textFont, .foregroundColor: Theme.fresh, .paragraphStyle: p]))
        }
        return s
    }

    static func textHeight(_ s: String, width: CGFloat, font: NSFont, max: CGFloat) -> CGFloat {
        let a = NSAttributedString(string: s.isEmpty ? " " : s, attributes: [.font: font, .paragraphStyle: paragraph()])
        return Swift.min(max, textHeight(a, width: width))
    }

    static func textHeight(_ a: NSAttributedString, width: CGFloat) -> CGFloat {
        let (lm, tc, storage) = layout(a, width: width)
        return withExtendedLifetime(storage) { ceil(lm.usedRect(for: tc).height) }
    }

    static func layout(_ a: NSAttributedString, width: CGFloat) -> (NSLayoutManager, NSTextContainer, NSTextStorage) {
        let storage = NSTextStorage(attributedString: a)
        let lm = NSLayoutManager()
        let tc = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        tc.lineFragmentPadding = 0
        lm.addTextContainer(tc)
        storage.addLayoutManager(lm)
        lm.ensureLayout(for: tc)
        return (lm, tc, storage)
    }
}

/// Draws the pill, the bird and the footer into the current NSGraphicsContext (not flipped).
enum PillDrawing {
    struct Hit { var cancel: CGRect = .zero; var finish: CGRect = .zero }

    @discardableResult
    static func draw(_ m: PillModel, in bounds: CGRect) -> Hit {
        var hit = Hit()
        let size = PillLayout.pillSize(m)
        let pill = CGRect(x: bounds.midX - size.width / 2, y: bounds.minY + PillLayout.bottom, width: size.width, height: size.height)
        let radius = min(22, size.height / 2)
        let path = NSBezierPath(roundedRect: pill, xRadius: radius, yRadius: radius)

        // shadow: one soft and one tight, so the card lifts off light and dark apps alike
        NSGraphicsContext.saveGraphicsState()
        let s1 = NSShadow(); s1.shadowColor = NSColor.black.withAlphaComponent(0.22); s1.shadowBlurRadius = 22; s1.shadowOffset = NSSize(width: 0, height: -6)
        s1.set()
        Theme.card.setFill(); path.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        let s2 = NSShadow(); s2.shadowColor = NSColor.black.withAlphaComponent(0.12); s2.shadowBlurRadius = 2; s2.shadowOffset = NSSize(width: 0, height: -1)
        s2.set()
        Theme.card.setFill(); path.fill()
        NSGraphicsContext.restoreGraphicsState()
        // hairline inside the edge
        let inner = NSBezierPath(roundedRect: pill.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
        inner.lineWidth = 1
        Theme.hairline.setStroke(); inner.stroke()

        if m.isCompact {
            drawCompact(m, pill: pill)
        } else {
            hit = drawLive(m, pill: pill)
        }
        drawBird(m, pill: pill)
        return hit
    }

    // MARK: live (listening / thinking)

    static func drawLive(_ m: PillModel, pill: CGRect) -> Hit {
        var hit = Hit()
        let pad = PillLayout.pad
        let textW = pill.width - 2 * pad
        let textTop = pill.maxY - pad
        let textBottom = pill.minY + PillLayout.footer
        let textRect = CGRect(x: pill.minX + pad, y: textBottom, width: textW, height: textTop - textBottom)

        if m.hasText {
            let a = PillLayout.attributed(m)
            let (lm, tc, storage) = PillLayout.layout(a, width: textW)
            defer { withExtendedLifetime(storage) {} }
            let used = lm.usedRect(for: tc)
            let scroll = max(0, ceil(used.height) - textRect.height)
            let ctx = NSGraphicsContext.current!.cgContext
            ctx.saveGState()
            ctx.clip(to: textRect)
            ctx.translateBy(x: textRect.minX, y: textRect.maxY)
            ctx.scaleBy(x: 1, y: -1)
            let prev = NSGraphicsContext.current
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            let range = lm.glyphRange(for: tc)
            lm.drawGlyphs(forGlyphRange: range, at: CGPoint(x: 0, y: -scroll))
            // caret dot after the newest word
            if m.phase != .thinking, range.length > 0 {
                let last = lm.boundingRect(forGlyphRange: NSRange(location: range.length - 1, length: 1), in: tc)
                let d: CGFloat = 8
                let c = CGRect(x: min(last.maxX + 6, textW - d), y: last.midY - scroll - d / 2 + 1, width: d, height: d)
                Theme.orange.setFill()
                NSBezierPath(ovalIn: c).fill()
            }
            NSGraphicsContext.current = prev
            ctx.restoreGState()
            if scroll > 0 {
                // fade the oldest lines out under the top edge
                let fade = CGRect(x: textRect.minX, y: textRect.maxY - 18, width: textRect.width, height: 18)
                NSGradient(starting: Theme.card.withAlphaComponent(0), ending: Theme.card)?.draw(in: fade, angle: 90)
            }
        } else {
            let ph = m.phase == .thinking ? "" : "Listening…"
            let a = NSAttributedString(string: ph, attributes: [.font: PillLayout.textFont, .foregroundColor: Theme.muted])
            a.draw(at: CGPoint(x: textRect.minX, y: textRect.maxY - PillLayout.lineHeight + 2))
        }

        // footer: level meter + status on the left, buttons on the right
        let fy = pill.minY + 11
        var x = pill.minX + pad
        if m.phase == .thinking {
            let dots = String(repeating: ".", count: 1 + (m.tick / 3) % 3)
            let a = NSAttributedString(string: "Writing it down" + dots, attributes: [.font: Theme.inter(12.5, .medium), .foregroundColor: Theme.muted])
            a.draw(at: CGPoint(x: x, y: fy + 1))
        } else {
            let bars = 5
            for i in 0..<bars {
                let need = Float(i + 1) / Float(bars + 1)
                let on = m.level >= need * 0.9
                let h: CGFloat = 4 + CGFloat(i) * 2.5
                let r = CGRect(x: x + CGFloat(i) * 5, y: fy + 4, width: 3, height: on ? h : 3)
                (on ? Theme.orange : Theme.ink.withAlphaComponent(0.18)).setFill()
                NSBezierPath(roundedRect: r, xRadius: 1.5, yRadius: 1.5).fill()
            }
            x += CGFloat(bars) * 5 + 8
            let status: String
            if m.locked { status = "Hands-free · tap \(m.keyName) to finish" }
            else if m.hasText { status = "Listening · let go of \(m.keyName) to finish" }
            else { status = "Let go of \(m.keyName) to finish" }
            let a = NSAttributedString(string: status, attributes: [.font: Theme.inter(12.5, .medium), .foregroundColor: Theme.muted])
            a.draw(at: CGPoint(x: x, y: fy + 1))
        }
        // buttons
        let d: CGFloat = 24
        let finish = CGRect(x: pill.maxX - pad - d + 4, y: pill.minY + 8, width: d, height: d)
        let cancel = finish.offsetBy(dx: -(d + 8), dy: 0)
        Theme.ink.withAlphaComponent(0.07).setFill()
        NSBezierPath(ovalIn: cancel).fill()
        let xp = NSBezierPath()
        let k: CGFloat = 4.5
        xp.move(to: CGPoint(x: cancel.midX - k, y: cancel.midY - k)); xp.line(to: CGPoint(x: cancel.midX + k, y: cancel.midY + k))
        xp.move(to: CGPoint(x: cancel.midX - k, y: cancel.midY + k)); xp.line(to: CGPoint(x: cancel.midX + k, y: cancel.midY - k))
        xp.lineWidth = 1.8; xp.lineCapStyle = .round
        Theme.ink.withAlphaComponent(0.55).setStroke(); xp.stroke()
        hit.cancel = cancel
        if m.phase != .thinking {
            Theme.orange.setFill()
            NSBezierPath(ovalIn: finish).fill()
            let cp = NSBezierPath()
            cp.move(to: CGPoint(x: finish.midX - 5, y: finish.midY))
            cp.line(to: CGPoint(x: finish.midX - 1.5, y: finish.midY - 3.5))
            cp.line(to: CGPoint(x: finish.midX + 5, y: finish.midY + 4))
            cp.lineWidth = 2.2; cp.lineCapStyle = .round; cp.lineJoinStyle = .round
            NSColor.white.setStroke(); cp.stroke()
            hit.finish = finish
        }
        return hit
    }

    // MARK: compact (done / error / notice)

    static func drawCompact(_ m: PillModel, pill: CGRect) {
        let pad = PillLayout.pad
        var x = pill.minX + pad + 2
        let msg = PillLayout.message(m)
        // a small mark on the left: orange check for done, calm ring for error, clipboard dot for notice
        let mark = CGRect(x: x, y: pill.midY - 9, width: 18, height: 18)
        switch m.phase {
        case .done:
            Theme.orange.setFill(); NSBezierPath(ovalIn: mark).fill()
            let cp = NSBezierPath()
            cp.move(to: CGPoint(x: mark.midX - 4, y: mark.midY)); cp.line(to: CGPoint(x: mark.midX - 1, y: mark.midY - 3)); cp.line(to: CGPoint(x: mark.midX + 4, y: mark.midY + 3.5))
            cp.lineWidth = 2; cp.lineCapStyle = .round; NSColor.white.setStroke(); cp.stroke()
        case .error:
            let ring = NSBezierPath(ovalIn: mark.insetBy(dx: 1, dy: 1)); ring.lineWidth = 2
            Theme.calm.setStroke(); ring.stroke()
            let bang = NSAttributedString(string: "!", attributes: [.font: Theme.inter(12, .bold), .foregroundColor: Theme.calm])
            bang.draw(at: CGPoint(x: mark.midX - bang.size().width / 2, y: mark.midY - bang.size().height / 2))
        default:
            Theme.blue.setFill(); NSBezierPath(ovalIn: mark.insetBy(dx: 4, dy: 4)).fill()
        }
        x += 28
        let w = PillLayout.compactTextWidth
        let font = Theme.inter(14, .medium)
        let a = NSAttributedString(string: msg, attributes: [.font: font, .foregroundColor: Theme.ink, .paragraphStyle: PillLayout.paragraph()])
        let h = min(3 * 20, PillLayout.textHeight(a, width: w))
        a.draw(with: CGRect(x: x, y: pill.midY - h / 2, width: w, height: h + 2), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    // MARK: the hornero

    static func drawBird(_ m: PillModel, pill: CGRect) {
        let r = SpriteRenderer.shared
        let st = m.spriteState
        let idx = m.phase == .notice ? 0 : r.frameIndex(st, tick: m.tick, level: m.level)
        guard let img = r.image(st, idx), let halo = r.halo(st, idx) else { return }
        let px = PillLayout.spritePx
        let w = CGFloat(SpriteSheet.width) * px, h = CGFloat(SpriteSheet.height) * px
        // perched on the top edge: the feet (row 20 of 22) stand on the rim.
        // live: on the left; compact: on the right so the message reads first.
        let x = m.isCompact ? pill.maxX - w - 6 : pill.minX + 14
        let rect = CGRect(x: x, y: pill.maxY - 2 * px + 1, width: w, height: h)
        let ctx = NSGraphicsContext.current!.cgContext
        ctx.saveGState()
        ctx.interpolationQuality = .none
        ctx.setAlpha(0.95)
        ctx.draw(halo, in: rect)
        ctx.setAlpha(1)
        ctx.draw(img, in: rect)
        ctx.restoreGState()

        // listening: a little song above the beak that follows his voice
        if m.phase == .listening, m.level > 0.12 {
            let n = m.level > 0.6 ? 3 : (m.level > 0.3 ? 2 : 1)
            for i in 0..<n {
                let bx = rect.maxX - 8 + CGFloat(i) * 7
                let by = rect.minY + 30 + CGFloat(i) * 5 + CGFloat((m.tick + i) % 2)
                let note = CGRect(x: bx, y: by, width: 4, height: 4)
                Theme.card.setFill(); NSBezierPath(rect: note.insetBy(dx: -1, dy: -1)).fill()
                Theme.orange.setFill(); NSBezierPath(rect: note).fill()
            }
        }
        // done: "+N words" on a small paper tag above the bird, a happy beat that rises a little
        if m.phase == .done, m.words > 0 {
            let rise = CGFloat(min(m.tick, 6)) * 1.2
            let num = NSAttributedString(string: "+\(m.words)", attributes: [.font: Theme.fraunces(17, .bold), .foregroundColor: Theme.orange])
            let unit = NSAttributedString(string: m.words == 1 ? " word" : " words", attributes: [.font: Theme.inter(11.5, .semibold), .foregroundColor: Theme.muted])
            let nw = num.size(), uw = unit.size()
            let tag = CGRect(x: rect.midX - (nw.width + uw.width + 16) / 2 + 4, y: rect.maxY - 6 + rise, width: nw.width + uw.width + 16, height: 24)
            NSGraphicsContext.saveGraphicsState()
            let sh = NSShadow(); sh.shadowColor = NSColor.black.withAlphaComponent(0.18); sh.shadowBlurRadius = 6; sh.shadowOffset = NSSize(width: 0, height: -2); sh.set()
            Theme.card.setFill(); NSBezierPath(roundedRect: tag, xRadius: 12, yRadius: 12).fill()
            NSGraphicsContext.restoreGraphicsState()
            let tp = NSBezierPath(roundedRect: tag.insetBy(dx: 0.5, dy: 0.5), xRadius: 11.5, yRadius: 11.5); tp.lineWidth = 1
            Theme.hairline.setStroke(); tp.stroke()
            num.draw(at: CGPoint(x: tag.minX + 8, y: tag.midY - nw.height / 2))
            unit.draw(at: CGPoint(x: tag.minX + 8 + nw.width, y: tag.midY - uw.height / 2 - 0.5))
        }
        // thinking: three small dots like mud pellets rising
        if m.phase == .thinking {
            for i in 0..<3 {
                let on = (m.tick / 3) % 3 >= i
                let d = CGRect(x: rect.maxX - 6 + CGFloat(i) * 7, y: rect.minY + 40 + CGFloat(i) * 3, width: 4, height: 4)
                Theme.card.setFill(); NSBezierPath(rect: d.insetBy(dx: -1, dy: -1)).fill()
                (on ? NSColor(hex: 0x8A6340) : NSColor(hex: 0x8A6340, alpha: 0.25)).setFill(); NSBezierPath(rect: d).fill()
            }
        }
    }
}
