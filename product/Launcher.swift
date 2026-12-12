// SPDX-License-Identifier: GPL-2.0-or-later
// The launcher's window. Outside it is a plain macOS window: toolbar, sidebar, menus and sheets are the system's own, so they
// take the system's material (Liquid Glass on macOS 26 and later), its light and dark appearance, accent colour and
// accessibility settings. Inside, the selected machine's pane (StageView) is drawn here in the manner of that machine's
// system (Look): its ground, a strip like its menu bar, the card as its Finder window; each system's emblem comes
// from the Ptolemy design kit (assets/guest-*.png), the metal from assets/launcher-art.py. No system artwork of Mac OS X or
// Mac OS 9 is used.
import AppKit
import QuartzCore

/* The accessibility display options: the system's, or the ones a snapshot asks for (Snapshot.swift). */
enum Env {
    static var transparencyOff: Bool?, contrastUp: Bool?, motionOff: Bool?
    static var reduceTransparency: Bool {
        transparencyOff ?? NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }
    static var increaseContrast: Bool { contrastUp ?? NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }
    static var reduceMotion: Bool { motionOff ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
}

enum Guest: String {  // the raw value: the system's name in the design kit (beta6 plan/design-kit)
    case tiger, leopard, panther, jaguar, puma, cheetah, os9 = "mac-os-9"
    init(_ identity: InstallerIdentity) {
        switch identity.system {
        case "Leopard": self = .leopard
        case "Panther": self = .panther
        case "Jaguar": self = .jaguar
        case "Puma": self = .puma
        case "Cheetah": self = .cheetah
        case "Mac OS 9": self = .os9
        default: self = .tiger
        }
    }
    /* The pane's manner: 10.0 and 10.1 have their own emblems (design kit) but Jaguar's Aqua pinstripes. */
    var look: Guest { self == .puma || self == .cheetah ? .jaguar : self }
}

enum Art {
    static func image(_ name: String) -> NSImage? {
        Bundle.main.url(forResource: name, withExtension: nil).flatMap { NSImage(contentsOf: $0) }
    }
    static let metal = image("launcher-metal.jpg")
    /* The system's emblem: assets/guest-<name>.png, 256 px (NSImage(named:) keeps it once loaded). */
    static func tile(_ guest: Guest) -> NSImage? { NSImage(named: "guest-\(guest.rawValue)") }
    /* Inside the stage: Lucida Grande, the system font of both guests (it is still installed on macOS), else the system's. */
    static func font(_ size: CGFloat, bold: Bool = false) -> NSFont {
        NSFont(name: bold ? "LucidaGrande-Bold" : "LucidaGrande", size: size)
            ?? (bold ? .boldSystemFont(ofSize: size) : .systemFont(ofSize: size))
    }
    static func rgb(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255,
            alpha: a)
    }
    /* "1.0 beta 6 · dev1": the bundle's version and the build label that tools/build-product.sh writes (PT_PRODUCT_LABEL).
     * The window's subtitle shows it. */
    static let version: String = {
        let info = Bundle.main.infoDictionary ?? [:]
        var s = (info["CFBundleShortVersionString"] as? String ?? "").replacingOccurrences(of: "b", with: " beta ")
        if let l = info["PtolemyBuildLabel"] as? String, !l.isEmpty { s += (s.isEmpty ? "" : " · ") + l }
        return s
    }()
    /* "Mac OS X Tiger 10.4.11", "Mac OS X Server 10.1": a system's full name, as the list and the pane show it. */
    static func fullName(_ identity: InstallerIdentity) -> String {
        identity.classic
            ? "Mac OS 9"
            : identity.server != nil
                ? "Mac OS X Server \(identity.version)"
                : identity.early ? "Mac OS X \(identity.version)" : "Mac OS X \(identity.system) \(identity.version)"
    }
    /* Aspect-fill an image into r (cropped by the current clip). */
    static func fill(_ image: NSImage?, _ r: NSRect, fraction: CGFloat = 1) {
        guard let i = image, i.size.width > 0, i.size.height > 0 else { return }
        let k = max(r.width / i.size.width, r.height / i.size.height)
        let w = i.size.width * k
        let h = i.size.height * k
        i.draw(
            in: NSRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h), from: .zero, operation: .sourceOver,
            fraction: fraction, respectFlipped: true, hints: nil)
    }
    /* Pinstripes: rows of a and b, step points each, from r's top. */
    static func stripes(_ r: NSRect, _ a: UInt32, _ b: UInt32, _ step: CGFloat) {
        rgb(a).setFill()
        r.fill()
        rgb(b).setFill()
        for y in stride(from: r.minY + step, to: r.maxY, by: 2 * step) {
            NSRect(x: r.minX, y: y, width: r.width, height: min(step, r.maxY - y)).fill()
        }
    }
    static func symbol(_ name: String, _ size: CGFloat, _ color: NSColor) -> NSImage? {
        let c = NSImage.SymbolConfiguration(pointSize: size, weight: .regular).applying(
            NSImage.SymbolConfiguration(paletteColors: [color]))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(c)
    }
}

/* A floating panel over the window's content: the system's glass on macOS 26 and later, a visual-effect view before, and
 * a plain opaque view when a snapshot asks for reduced transparency (the system does that itself for the first two).
 * NSGlassEffectView is reached by name, so the same source builds with the macOS 15 SDK. content fills the panel. */
enum GlassPanel {
    static func make(_ content: NSView, radius: CGFloat) -> NSView {
        if Env.transparencyOff == true {
            let v = NSBox()
            v.boxType = .custom
            v.borderWidth = 1
            v.borderColor = .separatorColor
            v.cornerRadius = radius
            v.fillColor = .windowBackgroundColor
            v.contentViewMargins = .zero
            v.contentView = content
            return v
        }
        if let type = NSClassFromString("NSGlassEffectView") as? NSObject.Type, let glass = type.init() as? NSView,
            glass.responds(to: NSSelectorFromString("setContentView:")),
            glass.responds(to: NSSelectorFromString("setCornerRadius:"))
        {
            glass.setValue(radius, forKey: "cornerRadius")
            glass.setValue(content, forKey: "contentView")
            return glass
        }
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .withinWindow
        v.state = .active
        v.wantsLayer = true
        v.layer?.cornerRadius = radius
        v.layer?.masksToBounds = true
        content.frame = v.bounds
        content.autoresizingMask = [.width, .height]
        v.addSubview(content)
        return v
    }
}

/* The stage in the manner of the machine's system (b6-c96, the owner's pick of the 1.12 mock-up): the ground as its
 * desktop and windows (brushed metal for Tiger and Panther, Leopard's slate, Jaguar's pinstripes, Platinum), a strip in
 * the manner of its menu bar along the top, and the card as one of its Finder windows - title bar, controls, body -
 * around the white well with the text. Those systems had no dark appearance: in the Mac's dark appearance only the ground
 * darkens. All of it is drawn here from gradients and lines; no artwork of Apple. */
struct Look {
    let guest: Guest, dark: Bool, contrast: Bool, opaque: Bool
    /* The card's text, on the white well. */
    var text: NSColor { Art.rgb(contrast ? 0x000000 : 0x1c1e21) }
    var dim: NSColor { contrast ? text : Art.rgb(0x4a525d) }
    var accent: NSColor { Art.rgb(guest == .os9 ? (contrast ? 0x22226e : 0x3a3a7a) : (contrast ? 0x0b3a78 : 0x245a9c)) }
    /* What stands on the ground (the dock): light on Leopard's slate and on the darkened ground. */
    var groundText: NSColor { guest == .leopard || dark ? Art.rgb(contrast ? 0xffffff : 0xf0f1f3) : text }
    var wellFill: NSColor { .white }
    var wellEdge: NSColor { contrast ? .black : Art.rgb(guest == .os9 ? 0x555555 : 0x8c929a) }
    var rule: NSColor { text.withAlphaComponent(contrast ? 0.6 : 0.14) }
    var titleHeight: CGFloat { guest == .leopard ? 36 : guest == .os9 ? 20 : 22 }
    /* A pill's gradient stops (top, above the middle, below it, bottom), ink and edge. */
    func pill(_ primary: Bool) -> (stops: [UInt32], ink: UInt32, edge: UInt32) {
        if guest == .os9 { return ([0xf6f6f6, 0xe4e4e4, 0xdadada, 0xcfcfcf], 0x000000, 0x000000) }  // Platinum's grey button
        if primary { return ([0xb4dbff, 0x5fa6ee, 0x2f82e2, 0x8fcbff], 0x04203f, 0x1a4d92) }
        return ([0xffffff, 0xeef0f3, 0xdfe2e6, 0xf8f9fa], 0x1c1e21, 0x858b94)
    }
    /* The strip along the top in the manner of the system's menu bar: the machine's name in bold, two titles, its state
     * at the right. A picture only: the commands are in the Mac's own menus and in the dock. */
    func paintMenuStrip(_ r: NSRect, name: String, state: String) {
        switch guest {
        case .jaguar, .puma, .cheetah: Art.stripes(r, 0xffffff, 0xf1f1f1, 2)
        case .panther: NSGradient(colors: [Art.rgb(0xffffff), Art.rgb(0xf2f2f2)])?.draw(in: r, angle: 90)
        case .tiger:
            NSGradient(colors: [0xfdfdfd, 0xefefef, 0xe1e1e1, 0xececec].map { Art.rgb($0) }, atLocations: [0, 0.5, 0.51, 1],
                colorSpace: .sRGB)?.draw(in: r, angle: 90)
        case .leopard:  // translucent over the slate
            NSGradient(colors: [NSColor(white: 1, alpha: opaque ? 1 : 0.78), NSColor(white: 0.91, alpha: opaque ? 1 : 0.62)])?
                .draw(in: r, angle: 90)
        case .os9:
            Art.rgb(0xdddddd).setFill()
            r.fill()
            NSColor.white.setFill()
            NSRect(x: r.minX, y: r.minY, width: r.width, height: 1).fill()
        }
        let line: [Guest: UInt32] = [.jaguar: 0x8f8f8f, .panther: 0x9ea2a8, .tiger: 0x6f6f6f, .os9: 0x555555]
        (guest == .leopard ? NSColor(white: 0, alpha: 0.35) : Art.rgb(line[guest] ?? 0)).setFill()
        NSRect(x: r.minX, y: r.maxY - 1, width: r.width, height: 1).fill(using: .sourceOver)
        func font(_ bold: Bool) -> NSFont {
            guest == .os9 ? .systemFont(ofSize: 12, weight: bold ? .heavy : .semibold) : Art.font(13, bold: bold)
        }
        /* The machine's name in bold, no menu titles: they would look like menus and do nothing (the owner, 1.12; lost
         * after dev1, the owner 2.12); the commands are in the Mac's own menus and in the dock. */
        let n: [NSAttributedString.Key: Any] = [.font: font(true), .foregroundColor: NSColor.black]
        (name as NSString).draw(at: NSPoint(x: r.minX + 14, y: r.midY - (name as NSString).size(withAttributes: n).height / 2), withAttributes: n)
        let a: [NSAttributedString.Key: Any] = [.font: font(false), .foregroundColor: Art.rgb(0x3b3b3b)]
        let z = (state as NSString).size(withAttributes: a)
        (state as NSString).draw(at: NSPoint(x: r.maxX - 14 - z.width, y: r.midY - z.height / 2), withAttributes: a)
    }
    /* The card as one of the system's Finder windows; r is the whole window, its title bar at the top. */
    func paintWindow(_ r: NSRect, title: String) {
        let t = titleHeight, radius: CGFloat = guest == .os9 ? 0 : 6, bar = NSRect(x: r.minX, y: r.minY, width: r.width, height: t)
        let shape = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()  // a flipped view: a positive height goes down
        shadow.shadowColor = NSColor(white: 0, alpha: guest == .os9 ? 0.22 : guest == .leopard ? 0.55 : 0.32)
        shadow.shadowOffset = guest == .os9 ? NSSize(width: 3, height: 4) : NSSize(width: 0, height: 8)
        shadow.shadowBlurRadius = guest == .os9 ? 0 : guest == .leopard ? 18 : 12
        shadow.set()
        Art.rgb(0xdddddd).setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        switch guest {
        case .jaguar, .puma, .cheetah: Art.stripes(r, 0xf6f6f6, 0xececec, 2)
        case .panther, .tiger:
            Art.rgb(guest == .panther ? 0xdcdfe3 : 0xc4c8cd).setFill()
            r.fill()
            Art.fill(Art.metal, r, fraction: guest == .panther ? 0.35 : 0.55)
        case .leopard:
            Art.rgb(0xe8e8e8).setFill()
            r.fill()
            NSGradient(colors: [Art.rgb(0xd6d6d6), Art.rgb(0xa9a9a9)])?.draw(in: bar, angle: 90)
        case .os9:
            Art.rgb(0xdddddd).setFill()
            r.fill()
        }
        if guest != .panther && guest != .tiger {  // metal runs on into the body; the others draw the bar's lower edge
            Art.rgb(guest == .leopard ? 0x6a6a6a : guest == .os9 ? 0x777777 : 0xa9a9a9).setFill()
            NSRect(x: r.minX, y: bar.maxY - 1, width: r.width, height: 1).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let edges: [Guest: UInt32] = [.jaguar: 0x7d7d7d, .panther: 0x7e848c, .tiger: 0x6d737b, .leopard: 0x5d5d5d, .os9: 0x000000]
        Art.rgb(edges[guest] ?? 0).setStroke()
        let edge = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        edge.lineWidth = 1
        edge.stroke()
        let a: [NSAttributedString.Key: Any] = [
            .font: guest == .os9 ? NSFont.systemFont(ofSize: 12, weight: .bold) : Art.font(13), .foregroundColor: Art.rgb(0x222222),
        ]
        let z = (title as NSString).size(withAttributes: a)
        let tx = (r.midX - z.width / 2).rounded(), ty = guest == .leopard ? bar.minY + 4 : bar.midY - z.height / 2
        if guest == .os9 {  // Platinum: a close box, stripes either side of the title, the zoom and collapse boxes
            let y = bar.midY - 5.5
            func box(_ x: CGFloat) {
                let b = NSRect(x: x, y: y, width: 11, height: 11)
                NSGradient(colors: [.white, Art.rgb(0xb5b5b5)])?.draw(in: b, angle: 90)
                Art.rgb(0x444444).setStroke()
                NSBezierPath(rect: b.insetBy(dx: 0.5, dy: 0.5)).stroke()
            }
            box(r.minX + 6)
            box(r.maxX - 34)
            box(r.maxX - 17)
            Art.stripes(NSRect(x: r.minX + 23, y: y, width: max(0, tx - 6 - r.minX - 23), height: 11), 0xf4f4f4, 0x9a9a9a, 1)
            let rx = tx + z.width + 6
            Art.stripes(NSRect(x: rx, y: y, width: max(0, r.maxX - 40 - rx), height: 11), 0xf4f4f4, 0x9a9a9a, 1)
        } else {  // the three buttons; in a flipped view the light sits at -y
            let colours: [(UInt32, UInt32, UInt32)] = [(0xffd9d6, 0xe2463f, 0xa61e19), (0xfff1c9, 0xe9b32b, 0xa8760d), (0xdff7d6, 0x4fb33d, 0x23731a)]
            for (i, c) in colours.enumerated() {
                let o = NSRect(x: r.minX + 9 + CGFloat(i) * 19, y: guest == .leopard ? bar.minY + 5 : bar.midY - 6, width: 12, height: 12)
                let p = NSBezierPath(ovalIn: o)
                NSGradient(colors: [Art.rgb(c.0), Art.rgb(c.1), Art.rgb(c.2)], atLocations: [0, 0.6, 1], colorSpace: .sRGB)?
                    .draw(in: p, relativeCenterPosition: NSPoint(x: 0, y: -0.45))
                NSColor(white: 0, alpha: 0.45).setStroke()
                p.lineWidth = 0.5
                p.stroke()
            }
        }
        var shade = a
        if guest != .jaguar && guest != .os9 {
            let s = NSShadow()
            s.shadowColor = NSColor(white: 1, alpha: 0.7)
            s.shadowOffset = NSSize(width: 0, height: 1)
            shade[.shadow] = s
        }
        (title as NSString).draw(at: NSPoint(x: tx, y: ty), withAttributes: shade)
    }
    func paintStage(_ r: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: r).addClip()
        switch guest {
        case .jaguar, .puma, .cheetah, .os9:
            /* Jaguar: Aqua's white with fine grey pinstripes; Mac OS 9: Platinum's flat light grey with a pinstriped band */
            Art.rgb(dark ? 0x2c2e32 : guest == .os9 ? 0xdcdcdc : 0xf2f2f2).setFill()
            r.fill()
            let step: CGFloat = guest == .os9 ? 2 : 4
            NSColor(white: dark ? 1 : 0, alpha: guest == .os9 ? 0.07 : 0.045).setFill()
            for y in stride(from: r.minY, to: guest == .os9 ? min(r.maxY, r.minY + 22) : r.maxY, by: step) {
                NSRect(x: r.minX, y: y, width: r.width, height: 1).fill(using: .sourceOver)
            }
        case .tiger, .panther:
            Art.rgb(dark ? 0x3a3d41 : 0xb9bcc1).setFill()
            r.fill()
            Art.fill(Art.metal, r)
            if guest == .panther && !dark {  // Panther's metal: lighter and cooler than Tiger's
                Art.rgb(0xeef2f8, 0.30).setFill()
                r.fill(using: .sourceOver)
            }
            if dark {
                Art.rgb(0x1e2023, 0.74).setFill()
                r.fill(using: .sourceOver)
            }
            NSGradient(colors: [
                NSColor(white: 1, alpha: dark ? 0.06 : 0.26), NSColor(white: 1, alpha: 0),
                NSColor(white: 0, alpha: dark ? 0.22 : 0.10),
            ])?.draw(in: r, angle: 90)
        case .leopard:
            NSGradient(colors: [Art.rgb(dark ? 0x3b3e44 : 0x767b84), Art.rgb(dark ? 0x1d1f23 : 0x484c54)])?.draw(
                in: r, angle: 90)
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}

/* What the stage shows; PtolemyApp fills it from the selected machine. */
struct StageModel {
    var guest: Guest?  // nil: no machine is selected
    var status = "", name = "", system = "", specs = "", note = "", primary = "", network = "On · Web gateway on"
    var primaryEnabled = true, actionsEnabled = false, busy = false
}
struct RowModel {
    var guest: Guest?
    var name = "", system = "", state = ""
    var running = false
}

/* A capsule button in the guest's manner: Aqua's gloss with a hard line across the middle. primary: the one action that
 * matters. A real NSButton: keyboard, focus ring and VoiceOver are the system's. */
final class PillButton: NSButton {
    let primary: Bool
    var look = Look(guest: .tiger, dark: false, contrast: false, opaque: false) { didSet { needsDisplay = true } }
    init(_ title: String, primary: Bool, target: AnyObject?, action: Selector?) {
        self.primary = primary
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        setButtonType(.momentaryPushIn)
        focusRingType = .exterior
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    override var isFlipped: Bool { true }
    private var capsule: NSBezierPath {
        let b = bounds.insetBy(dx: 0.5, dy: 0.5)
        return NSBezierPath(roundedRect: b, xRadius: b.height / 2, yRadius: b.height / 2)
    }
    override var intrinsicContentSize: NSSize {
        let w = (title as NSString).size(withAttributes: [.font: Art.font(13)]).width
        return NSSize(width: max(ceil(w) + 44, 96), height: 30)
    }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { capsule.fill() }
    override func draw(_ dirty: NSRect) {
        let b = bounds.insetBy(dx: 0.5, dy: 0.5), p = capsule, c = look.pill(primary)
        guard let g = NSGraphicsContext.current?.cgContext else { return }
        g.saveGState()
        if !isEnabled { g.setAlpha(0.45) }
        g.beginTransparencyLayer(auxiliaryInfo: nil)
        NSGraphicsContext.saveGraphicsState()
        p.addClip()
        NSGradient(colors: c.stops.map { Art.rgb($0) }, atLocations: [0, 0.5, 0.51, 1], colorSpace: .sRGB)?.draw(
            in: b, angle: 90)
        /* The light on the upper half: a soft lozenge under the top edge. */
        let shine = NSRect(x: b.minX + b.height * 0.3, y: b.minY + 1.5, width: b.width - b.height * 0.6, height: b.height * 0.42)
        NSGradient(colors: [NSColor(white: 1, alpha: look.contrast ? 0 : 0.62), NSColor(white: 1, alpha: 0.04)])?.draw(
            in: NSBezierPath(roundedRect: shine, xRadius: shine.height / 2, yRadius: shine.height / 2), angle: 90)
        if isHighlighted {
            NSColor(white: 0, alpha: 0.22).setFill()
            b.fill(using: .sourceOver)
        }
        NSGraphicsContext.restoreGraphicsState()
        (look.contrast ? look.wellEdge : Art.rgb(c.edge)).setStroke()
        p.lineWidth = look.contrast ? 1.5 : 1
        p.stroke()
        let shadow = NSShadow()
        shadow.shadowColor = c.ink == 0xffffff ? NSColor(white: 0, alpha: 0.45) : NSColor(white: 1, alpha: 0.5)
        shadow.shadowOffset = NSSize(width: 0, height: c.ink == 0xffffff ? 1 : -1)
        shadow.shadowBlurRadius = 0
        let a: [NSAttributedString.Key: Any] = [.font: Art.font(13), .foregroundColor: Art.rgb(c.ink), .shadow: shadow]
        let s = (title as NSString).size(withAttributes: a)
        (title as NSString).draw(
            at: NSPoint(x: bounds.midX - s.width / 2, y: bounds.midY - s.height / 2 - 0.5), withAttributes: a)
        g.endTransparencyLayer()
        g.restoreGState()
    }
}

/* One action in the dock: a symbol over its caption. */
final class DockItem: NSButton {
    let symbol: String
    var look = Look(guest: .tiger, dark: false, contrast: false, opaque: false) { didSet { needsDisplay = true } }
    init(_ title: String, symbol: String, target: AnyObject?, action: Selector?) {
        self.symbol = symbol
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        setButtonType(.momentaryPushIn)
        focusRingType = .exterior
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    override var isFlipped: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 4, dy: 4) }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 4), xRadius: 6, yRadius: 6).fill()
    }
    var symbolRect: NSRect { NSRect(x: bounds.midX - 22, y: 2, width: 44, height: 40) }
    func image(_ alpha: CGFloat = 1) -> NSImage? { Art.symbol(symbol, 30, look.groundText.withAlphaComponent(alpha)) }
    /// Where the symbol is drawn: centred in symbolRect, never scaled up. Its foot is where it stands on Leopard's shelf.
    func symbolFrame(_ i: NSImage) -> NSRect {
        let k = min(symbolRect.width / max(i.size.width, 1), symbolRect.height / max(i.size.height, 1), 1)
        let w = i.size.width * k, h = i.size.height * k
        return NSRect(x: symbolRect.midX - w / 2, y: symbolRect.maxY - h, width: w, height: h)
    }
    override func draw(_ dirty: NSRect) {
        // Switched off: still 3:1 against Leopard's slate (0.38 gave 2.2:1 - grey on grey).
        let f: CGFloat = !isEnabled ? (look.contrast ? 0.75 : 0.55) : isHighlighted ? 0.6 : 1
        if let i = image() {
            i.draw(in: symbolFrame(i), from: .zero, operation: .sourceOver, fraction: f, respectFlipped: true, hints: nil)
        }
        let a: [NSAttributedString.Key: Any] = [.font: Art.font(11), .foregroundColor: look.groundText.withAlphaComponent(f)]
        let s = (title as NSString).size(withAttributes: a)
        (title as NSString).draw(at: NSPoint(x: bounds.midX - s.width / 2, y: bounds.height - s.height - 3), withAttributes: a)
    }
}

/* The dock of the machine's actions: a flat translucent strip, Platinum's grey one, or Leopard's shelf with the symbols'
 * reflections. */
final class DockView: NSView {
    let items: [DockItem]
    var look = Look(guest: .tiger, dark: false, contrast: false, opaque: false) {
        didSet {
            items.forEach { $0.look = look }
            needsDisplay = true
        }
    }
    static let itemWidth: CGFloat = 116, height: CGFloat = 84
    init(_ items: [DockItem]) {
        self.items = items
        super.init(frame: .zero)
        items.forEach(addSubview)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel("Machine actions")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    override var isFlipped: Bool { true }
    var fittingWidth: CGFloat { CGFloat(items.count) * DockView.itemWidth + 24 }
    override func layout() {
        super.layout()
        for (i, item) in items.enumerated() {
            item.frame = NSRect(x: 12 + CGFloat(i) * DockView.itemWidth, y: 0, width: DockView.itemWidth, height: bounds.height)
        }
    }
    override func draw(_ dirty: NSRect) {
        let b = bounds.insetBy(dx: 0.5, dy: 0.5)
        if look.guest == .os9 && !look.dark {  // Platinum: square, grey, a light top-left edge
            Art.rgb(0xdddddd).setFill()
            b.fill()
            Art.rgb(0x555555).setStroke()
            NSBezierPath(rect: b).stroke()
            NSColor.white.setFill()
            NSRect(x: b.minX + 1, y: b.minY + 1, width: b.width - 2, height: 1).fill()
            return
        }
        if look.guest != .leopard {
            let p = NSBezierPath(roundedRect: b, xRadius: 5, yRadius: 5)
            (look.opaque
                ? Art.rgb(look.dark ? 0x2a2c30 : 0xdfe2e6) : NSColor(white: 1, alpha: look.dark ? 0.08 : 0.34)).setFill()
            p.fill()
            (look.contrast ? look.wellEdge : NSColor(white: 1, alpha: look.dark ? 0.22 : 0.80)).setStroke()
            p.lineWidth = 1
            p.stroke()
            return
        }
        /* The shelf: seen from above, its far edge shorter than the near one; a bright line along the far edge. The
         * symbols stand on it (their feet a little past the far edge, as on Leopard's Dock), their captions are under it. */
        let top = b.minY + 37, foot = b.minY + 64, lean: CGFloat = 20
        let shelf = NSBezierPath()
        shelf.move(to: NSPoint(x: b.minX + lean, y: top))
        shelf.line(to: NSPoint(x: b.maxX - lean, y: top))
        shelf.line(to: NSPoint(x: b.maxX, y: foot))
        shelf.line(to: NSPoint(x: b.minX, y: foot))
        shelf.close()
        if look.opaque {
            Art.rgb(look.dark ? 0x34373c : 0x5a5e66).setFill()
            shelf.fill()
        } else {
            NSGradient(colors: [NSColor(white: 1, alpha: 0.26), NSColor(white: 1, alpha: 0.08)])?.draw(in: shelf, angle: 90)
        }
        NSColor(white: 1, alpha: look.contrast ? 1 : 0.55).setFill()
        NSRect(x: b.minX + lean, y: top, width: b.width - 2 * lean, height: 1).fill(using: .sourceOver)
        if look.contrast || look.opaque { return }
        NSGraphicsContext.saveGraphicsState()
        shelf.addClip()
        for item in items {
            /* The reflection: the symbol again, upside down under its own foot (an image drawn unflipped in a flipped view). */
            guard let i = item.image() else { continue }
            let s = item.symbolFrame(i)
            i.draw(
                in: NSRect(x: item.frame.minX + s.minX, y: s.maxY + 1, width: s.width, height: s.height),
                from: .zero, operation: .sourceOver, fraction: 0.16, respectFlipped: false, hints: nil)
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}

/* The selected machine's pane, in the manner of its system. */
final class StageView: NSView {
    private(set) var model = StageModel()
    var dropTarget = false {
        didSet {
            // In the view tree only while an image is over the window: drawn off screen, hidden glass still shows.
            if dropTarget { addSubview(badge) } else { badge.removeFromSuperview() }
            needsDisplay = true
        }
    }
    let primary: PillButton, dock: DockView
    private let status = NSTextField(labelWithString: ""), name = NSTextField(labelWithString: ""),
        system = NSTextField(labelWithString: ""), specs = NSTextField(labelWithString: ""),
        note = NSTextField(wrappingLabelWithString: ""), sharedHead = NSTextField(labelWithString: "SHARED WITH THE MAC"),
        sharedText = NSTextField(labelWithString: "Clipboard, dropped files, sound"),
        netHead = NSTextField(labelWithString: "NETWORK"), netText = NSTextField(labelWithString: "On · Web gateway on"),
        hint = NSTextField(wrappingLabelWithString: "Drop a Mac OS 9, Jaguar, Panther, Tiger or Leopard install disc image here"),
        spinner = NSProgressIndicator(), plate = NSImageView()
    private let badge: NSView
    init(target: AnyObject?) {
        primary = PillButton("New Machine…", primary: true, target: target, action: #selector(PtolemyApp.primaryAction))
        dock = DockView([
            DockItem("Settings…", symbol: "gearshape", target: target, action: #selector(PtolemyApp.settings)),
            DockItem("Show in Finder", symbol: "folder", target: target, action: #selector(PtolemyApp.reveal)),
            DockItem("Web Pages…", symbol: "globe", target: target, action: #selector(PtolemyApp.aboutWeb)),
            DockItem("Move to Trash…", symbol: "trash", target: target, action: #selector(PtolemyApp.remove)),
        ])
        let word = NSTextField(labelWithString: "Drop to add a machine")
        word.font = .systemFont(ofSize: 15, weight: .semibold)
        word.alignment = .center
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 44))
        word.frame = NSRect(x: 0, y: 12, width: 260, height: 20)
        word.autoresizingMask = [.width]
        holder.addSubview(word)
        badge = GlassPanel.make(holder, radius: 22)
        super.init(frame: NSRect(x: 0, y: 0, width: 790, height: 680))
        wantsLayer = true
        primary.keyEquivalent = "\r"
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        plate.imageScaling = .scaleProportionallyUpOrDown
        plate.setAccessibilityElement(false)
        hint.alignment = .center
        note.maximumNumberOfLines = 2
        [status, name, system, specs, note, sharedHead, sharedText, netHead, netText, hint].forEach {
            $0.lineBreakMode = $0 === note || $0 === hint ? .byWordWrapping : .byTruncatingTail
            addSubview($0)
        }
        [plate, primary, spinner, dock].forEach(addSubview)
        apply(animated: false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    override var isFlipped: Bool { true }
    var look: Look {
        Look(
            guest: (model.guest ?? .tiger).look, dark: effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua,
            contrast: Env.increaseContrast, opaque: Env.reduceTransparency)
    }
    func show(_ m: StageModel) {
        let changed = m.guest != model.guest
        model = m
        apply(animated: changed)
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        apply(animated: false)
    }
    private func apply(animated: Bool) {
        let k = look
        if animated && !Env.reduceMotion && window != nil {  // a short cross-fade when the system, and so the look, changes
            let t = CATransition()
            t.type = .fade
            t.duration = 0.18
            layer?.add(t, forKey: "look")
        }
        func set(_ l: NSTextField, _ s: String, _ size: CGFloat, _ bold: Bool, _ color: NSColor) {
            l.stringValue = s
            l.font = Art.font(size, bold: bold)
            l.textColor = color
        }
        set(status, model.status.uppercased(), 11, true, k.accent)
        set(name, model.name, 26, true, k.text)
        set(system, model.system, 13, false, k.text)
        set(specs, model.specs, 12, false, k.dim)
        set(note, model.note, 11, false, k.dim)
        set(sharedHead, sharedHead.stringValue, 10, true, k.dim)
        set(sharedText, sharedText.stringValue, 12, false, k.text)
        set(netHead, netHead.stringValue, 10, true, k.dim)
        set(netText, model.network, 12, false, k.text)
        set(hint, hint.stringValue, 12, false, k.dim)
        primary.title = model.primary
        primary.isEnabled = model.primaryEnabled
        primary.look = k
        dock.look = k
        dock.items.forEach { $0.isEnabled = model.actionsEnabled }
        let has = model.guest != nil
        plate.image = model.guest.flatMap(Art.tile)
        plate.isHidden = !has
        hint.isHidden = has
        dock.isHidden = !has
        [sharedHead, sharedText, netHead, netText].forEach { $0.isHidden = !has }
        if model.busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        spinner.appearance = NSAppearance(named: .aqua)  // on the white well
        needsLayout = true
        needsDisplay = true
    }
    /* Under the toolbar the pane goes on (full-size content); its own content - the well and, below it, the dock - sits
     * in the middle of what is left under the safe area. */
    private var well: NSRect {
        let has = model.guest != nil, top = safeAreaInsets.top + (has ? Self.strip : 0), frame = has ? look.titleHeight + 12 : 0
        let h: CGFloat = has ? 262 : 204, group = h + (has ? frame + 12 + 24 + DockView.height : 0)
        return NSRect(
            x: 24, y: top + max(20, ((bounds.height - top - group) / 2).rounded() - 10) + frame, width: bounds.width - 48, height: h)
    }
    static let strip: CGFloat = 22  // the menu strip's height
    private var side: NSRect {  // the tile, or the place to drop an image
        let w = well
        return NSRect(x: w.maxX - 24 - 132, y: w.minY + 24, width: 132, height: 132)
    }
    override func draw(_ dirty: NSRect) {
        let k = look, w = well.insetBy(dx: 0.5, dy: 0.5)
        k.paintStage(bounds)
        var radius: CGFloat = 9
        if model.guest != nil {
            k.paintMenuStrip(NSRect(x: 0, y: safeAreaInsets.top, width: bounds.width, height: Self.strip), name: model.name, state: model.status)
            let t = k.titleHeight
            k.paintWindow(NSRect(x: w.minX - 12, y: w.minY - 12 - t, width: w.width + 24, height: w.height + 24 + t), title: model.name)
            radius = k.guest == .panther || k.guest == .tiger ? 4 : 0
        }
        let p = NSBezierPath(roundedRect: w, xRadius: radius, yRadius: radius)
        k.wellFill.setFill()
        p.fill()
        k.wellEdge.setStroke()
        p.lineWidth = k.contrast ? 1.5 : 1
        p.stroke()
        if model.guest != nil {
            k.rule.setFill()
            NSRect(x: w.minX + 24, y: w.minY + 196, width: w.width - 48, height: 1).fill(using: .sourceOver)
        } else {
            let d = NSBezierPath(roundedRect: side.insetBy(dx: 0.5, dy: 0.5), xRadius: 14, yRadius: 14)
            d.setLineDash([5, 4], count: 2, phase: 0)
            k.dim.setStroke()
            d.lineWidth = 1.5
            d.stroke()
        }
        if dropTarget {
            let r = NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 6), xRadius: 12, yRadius: 12)
            NSColor.controlAccentColor.setStroke()
            r.lineWidth = 3
            r.stroke()
        }
    }
    override func layout() {
        super.layout()
        let w = well, s = side, x = w.minX + 24
        let wide = w.width >= 470  // a narrow pane keeps the text and gives up the tile
        let tw = w.width - 48 - (wide ? s.width + 24 : 0)
        plate.frame = s
        plate.isHidden = !wide || model.guest == nil
        hint.frame = s.insetBy(dx: 10, dy: 28)
        hint.isHidden = !wide || model.guest != nil
        status.frame = NSRect(x: x, y: w.minY + 22, width: tw, height: 14)
        name.frame = NSRect(x: x, y: w.minY + 40, width: tw, height: 34)
        system.frame = NSRect(x: x, y: w.minY + 78, width: tw, height: 18)
        specs.frame = NSRect(x: x, y: w.minY + 98, width: tw, height: 16)
        let ps = primary.intrinsicContentSize
        primary.frame = NSRect(x: x, y: w.minY + 126, width: ps.width, height: ps.height)
        spinner.frame = NSRect(x: primary.frame.maxX + 12, y: w.minY + 133, width: 16, height: 16)
        note.frame = NSRect(x: x, y: w.minY + 162, width: w.width - 48, height: 30)
        let half = (w.width - 48) / 2
        sharedHead.frame = NSRect(x: x, y: w.minY + 212, width: half - 12, height: 13)
        sharedText.frame = NSRect(x: x, y: w.minY + 228, width: half - 12, height: 16)
        netHead.frame = NSRect(x: x + half, y: w.minY + 212, width: half - 12, height: 13)
        netText.frame = NSRect(x: x + half, y: w.minY + 228, width: half - 12, height: 16)
        let dw = min(dock.fittingWidth, bounds.width - 48)
        dock.frame = NSRect(x: ((bounds.width - dw) / 2).rounded(), y: w.maxY + 36, width: dw, height: DockView.height)
        badge.frame = NSRect(x: bounds.midX - 130, y: bounds.midY - 22, width: 260, height: 44)
    }
}

/* One machine in the sidebar: its system's tile, its name, the system's full name with the build, its state. */
final class MachineCell: NSTableCellView {
    private let tile = NSImageView(), name = NSTextField(labelWithString: ""), system = NSTextField(labelWithString: ""),
        state = NSTextField(labelWithString: ""), dot = NSImageView()
    override init(frame: NSRect) {
        super.init(frame: frame)
        name.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        system.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        state.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        system.textColor = .secondaryLabelColor
        state.textColor = .secondaryLabelColor
        [name, system, state].forEach { $0.lineBreakMode = .byTruncatingTail }
        tile.imageScaling = .scaleProportionallyUpOrDown
        tile.setAccessibilityElement(false)
        dot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: "Running")
        dot.contentTintColor = .systemGreen
        dot.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 8, weight: .regular)
        let text = NSStackView(views: [name, system, state])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        let row = NSStackView(views: [tile, text, dot])
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        textField = name
        imageView = tile
        text.setContentHuggingPriority(.defaultLow, for: .horizontal)
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            tile.widthAnchor.constraint(equalToConstant: 40), tile.heightAnchor.constraint(equalToConstant: 40),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    func show(_ m: RowModel) {
        name.stringValue = m.name
        system.stringValue = m.system
        state.stringValue = m.state
        tile.image = m.guest.flatMap(Art.tile) ?? NSImage(systemSymbolName: "questionmark.square.dashed", accessibilityDescription: nil)
        dot.isHidden = !m.running
    }
}

/* The sidebar: the machines in the system's source list (selection, arrow keys, VoiceOver are the table's own). */
final class SidebarController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView(), scroll = NSScrollView()
    private let foot = NSTextField(wrappingLabelWithString: "Drop a Mac OS 9, Jaguar, Panther, Tiger or Leopard install disc image onto the window to add a machine.")
    private var rows = [RowModel](), setting = false
    var selected: ((Int) -> Void)?
    var moved: ((Int, Int) -> Void)?  // a row dragged from one place to the gap before another
    /* Snapshots: no sidebar material and no vibrant rows - drawn off screen those come out as a hole in the window. */
    var flat = false
    var geometry: String { "\(table.numberOfRows) rows, table \(table.frame), drawn rows \(table.rows(in: table.visibleRect))" }
    override func loadView() {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 250, height: 680))
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("machine"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = flat ? .inset : .sourceList
        if flat { table.backgroundColor = .clear }
        table.rowHeight = 62
        table.allowsEmptySelection = false
        table.allowsMultipleSelection = false
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Machines")
        table.registerForDraggedTypes([.ptMachineRow])
        table.draggingDestinationFeedbackStyle = .gap
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = true
        foot.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        foot.textColor = .secondaryLabelColor
        foot.alignment = .center
        [scroll, foot].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview($0)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: v.topAnchor), scroll.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: foot.topAnchor, constant: -8),
            foot.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 16),
            foot.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -16),
            foot.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -14),
        ])
        view = v
    }
    func set(_ list: [RowModel], selected index: Int) {
        _ = view
        setting = true
        rows = list
        table.reloadData()
        if list.indices.contains(index) { table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false) }
        setting = false
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? MachineCell ?? MachineCell(frame: .zero)
        cell.identifier = id
        cell.show(rows[row])
        return cell
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        if !setting && table.selectedRow >= 0 { selected?(table.selectedRow) }
    }
    /* Rows are rearranged by dragging; a disc image dropped on the window is not a row and goes to the window. */
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let item = NSPasteboardItem()
        item.setString(String(row), forType: .ptMachineRow)
        return item
    }
    func tableView(
        _ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
        proposedDropOperation op: NSTableView.DropOperation
    ) -> NSDragOperation {
        guard info.draggingSource as? NSTableView === table else { return [] }
        if op == .on { tableView.setDropRow(row, dropOperation: .above) }
        return .move
    }
    func tableView(
        _ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation
    ) -> Bool {
        guard let s = info.draggingPasteboard.pasteboardItems?.first?.string(forType: .ptMachineRow), let from = Int(s),
            row != from, row != from + 1
        else { return false }
        moved?(from, row)
        return true
    }
}
extension NSPasteboard.PasteboardType { static let ptMachineRow = NSPasteboard.PasteboardType("org.ptolemy.machine-row") }

/* A titled window that stays where it is put, off any screen: snapshots draw it without showing it (Snapshot.swift). */
final class OffscreenWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

extension NSToolbarItem.Identifier {
    static let ptNew = NSToolbarItem.Identifier("ptolemy.new"), ptPrimary = NSToolbarItem.Identifier("ptolemy.primary"),
        ptSettings = NSToolbarItem.Identifier("ptolemy.settings"), ptReport = NSToolbarItem.Identifier("ptolemy.report")
}

/* The window: a toolbar, the sidebar of machines and the stage, in a split view. target: PtolemyApp (nil in snapshots). */
final class MainWindow: NSObject, NSToolbarDelegate {
    let window: NSWindow, sidebar = SidebarController(), stage: StageView, split = NSSplitViewController()
    private weak var target: AnyObject?
    private var primaryItem: NSToolbarItem?
    init(target: AnyObject?, offscreen: Bool = false) {
        self.target = target
        stage = StageView(target: target)
        let frame = NSRect(x: 0, y: 0, width: 1040, height: 680)
        let mask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window =
            offscreen
            ? OffscreenWindow(contentRect: frame, styleMask: mask, backing: .buffered, defer: false)
            : NSWindow(contentRect: frame, styleMask: mask, backing: .buffered, defer: false)
        super.init()
        let content = NSViewController()
        content.view = stage
        sidebar.flat = offscreen
        let side = offscreen ? NSSplitViewItem(viewController: sidebar) : NSSplitViewItem(sidebarWithViewController: sidebar)
        side.minimumThickness = 230
        side.maximumThickness = 340
        let main = NSSplitViewItem(viewController: content)
        main.minimumThickness = 520
        split.addSplitViewItem(side)
        split.addSplitViewItem(main)
        window.title = "Ptolemy"
        window.subtitle = Art.version
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.contentViewController = split
        window.setContentSize(frame.size)
        window.minSize = NSSize(width: 900, height: 600)
        let bar = NSToolbar(identifier: "ptolemy.main")
        bar.delegate = self
        bar.displayMode = .iconOnly
        window.toolbar = bar
        window.registerForDraggedTypes([.fileURL])  // the window's delegate receives the drop (PtolemyApp)
    }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, .ptNew, .ptPrimary, .ptSettings, .ptReport]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.space]
    }
    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        let spec: (label: String, symbol: String, action: Selector)
        switch id {
        case .ptNew: spec = ("New Machine", "plus", #selector(PtolemyApp.newMachine))
        case .ptPrimary: spec = ("Start", "play.fill", #selector(PtolemyApp.primaryAction))
        case .ptSettings: spec = ("Settings", "gearshape", #selector(PtolemyApp.settings))
        case .ptReport: spec = ("Report a Problem", "exclamationmark.bubble", #selector(PtolemyApp.report))
        default: return nil
        }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = spec.label
        item.paletteLabel = spec.label
        item.toolTip = spec.label
        item.image = NSImage(systemSymbolName: spec.symbol, accessibilityDescription: spec.label)
        item.isBordered = true
        item.target = target
        item.action = spec.action
        if id == .ptPrimary { primaryItem = item }
        return item
    }
    /* The toolbar's main item says what the stage's button says: Start Tiger, Show Tiger's Window, Continue Installation. */
    func setPrimary(_ title: String, showsWindow: Bool) {
        primaryItem?.label = title
        primaryItem?.toolTip = title
        primaryItem?.image = NSImage(systemSymbolName: showsWindow ? "macwindow" : "play.fill", accessibilityDescription: title)
    }
}

/* The new machine's sheet: install image, name, disk size, in the system's controls. PtolemyApp sets the handlers. */
final class NewMachineForm: NSObject {
    let window: NSWindow
    let name = NSTextField(string: "Tiger"),
        chosen = NSTextField(wrappingLabelWithString: "Choose a Mac OS 9, Jaguar, Panther, Tiger or Leopard install disc image, or drop it onto the window."),
        diskLabel = NSTextField(labelWithString: "40 GB"),
        slider = NSSlider(value: 40, minValue: 8, maxValue: 2047, target: nil, action: nil)
    var choose: (() -> Void)?, create: (() -> Void)?, cancel: (() -> Void)?
    override init() {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 250), styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        let title = NSTextField(labelWithString: "New Machine")
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        let pick = NSButton(title: "Choose Install DVD…", target: self, action: #selector(pressChoose))
        let no = NSButton(title: "Cancel", target: self, action: #selector(pressCancel))
        let yes = NSButton(title: "Create and Install", target: self, action: #selector(pressCreate))
        yes.keyEquivalent = "\r"
        no.keyEquivalent = "\u{1b}"
        slider.target = self
        slider.action = #selector(slide)
        slider.setAccessibilityLabel("Disk size")
        chosen.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        chosen.textColor = .secondaryLabelColor
        chosen.preferredMaxLayoutWidth = 330
        diskLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        func head(_ s: String) -> NSTextField {
            let l = NSTextField(labelWithString: s)
            l.alignment = .right
            return l
        }
        let disk = NSStackView(views: [slider, diskLabel])
        disk.spacing = 10
        let source = NSStackView(views: [pick, chosen])
        source.orientation = .vertical
        source.alignment = .leading
        source.spacing = 6
        let grid = NSGridView(views: [[head("Install DVD:"), source], [head("Name:"), name], [head("Disk size:"), disk]])
        grid.rowSpacing = 14
        grid.columnSpacing = 10
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        name.widthAnchor.constraint(equalToConstant: 240).isActive = true
        slider.widthAnchor.constraint(equalToConstant: 240).isActive = true
        let buttons = NSStackView(views: [no, yes])
        buttons.spacing = 10
        let stack = NSStackView(views: [title, grid, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(stack)
        window.contentView = root
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor), stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            buttons.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -24),
        ])
        window.initialFirstResponder = name
    }
    @objc private func pressChoose() { choose?() }
    @objc private func pressCreate() { create?() }
    @objc private func pressCancel() { cancel?() }
    @objc private func slide() {
        slider.doubleValue = slider.doubleValue.rounded()
        diskLabel.stringValue = "\(Int(slider.doubleValue)) GB"
    }
}

/* A boot display mode as the settings name it: "1280 × 800 (16:10)"; "screen" fits the Mac's screen. */
func displayName(_ mode: String) -> String {
    let p = mode.split(separator: "x").compactMap { Int($0) }
    guard p.count == 2 else { return "Fit the Screen" }
    let ratio = p[0] * 3 == p[1] * 4 ? "4:3" : p[0] * 10 == p[1] * 16 ? "16:10" : "16:9"
    return "\(p[0]) × \(p[1]) (\(ratio))"
}

/* Settings: the display profile; the display mode counts only for Custom. */
final class ProfilePopUp: NSPopUpButton {
    var custom: NSControl?
    @objc func changed() { custom?.isEnabled = indexOfSelectedItem == displayProfiles.firstIndex(of: "custom") }
}

/* The Mac's screen for the display profiles (profileMode): the display of that name, else the main one; a titled
 * window's title bar on it. */
func hostScreen(_ name: String? = nil) -> HostScreen? {
    guard let s = NSScreen.screens.first(where: { $0.localizedName == name }) ?? NSScreen.main else { return nil }
    let f = s.frame, i = s.safeAreaInsets, v = s.visibleFrame, c = NSRect(x: 0, y: 0, width: 100, height: 100)
    let title = NSWindow.frameRect(forContentRect: c, styleMask: [.titled, .closable, .miniaturizable, .resizable]).height - 100
    return HostScreen(
        safeW: f.width - i.left - i.right, safeH: f.height - i.top - i.bottom, visibleX: v.minX, visibleY: v.minY,
        visibleW: v.width, visibleH: v.height, title: title, scale: s.backingScaleFactor)
}

/* The machine's settings: an alert with display profile, processor, graphics, memory, display, picture and disk. Returns
 * the alert and its controls. */
func settingsAlert(_ item: Installation) -> (
    alert: NSAlert, profile: NSPopUpButton, screen: NSPopUpButton, cpu: NSPopUpButton, gpu: NSPopUpButton, vram: NSPopUpButton,
    ram: NSPopUpButton, disk: NSTextField,
    display: NSPopUpButton, upscale: NSButton, scale: NSPopUpButton, network: NSPopUpButton
) {
    let alert = NSAlert()
    alert.messageText = "Settings for \(item.name)"
    alert.informativeText = "\(Art.fullName(item.shownIdentity)) (\(item.shownIdentity.shownBuild))"
    alert.addButton(withTitle: "Save")
    alert.addButton(withTitle: "Cancel")
    if item.phase != .ready { alert.addButton(withTitle: "Resume Installer") }
    let cpu = NSPopUpButton()
    cpu.addItems(withTitles: cpuChoices(item).map { "PowerPC " + $0.name })
    cpu.selectItem(at: cpuChoices(item).firstIndex(where: { $0.id == item.cpu }) ?? 0)
    /* The card is the system's (gpuChoices); with Option held, or a card taken that way before, the others too. */
    let gpu = NSPopUpButton()
    for c in gpuChoices(item, all: NSEvent.modifierFlags.contains(.option) || item.gpu != nil) {
        gpu.addItem(withTitle: c.name)
        gpu.lastItem?.representedObject = c.id
    }
    gpu.selectItem(at: max(0, gpu.indexOfItem(withRepresentedObject: item.card)))
    gpu.isEnabled = gpu.numberOfItems > 1
    /* Tiger and Leopard: the card's memory (vramChoices); the row is hidden for the other systems. */
    let vram = NSPopUpButton()
    for v in vramChoices(item) {
        vram.addItem(withTitle: "\(v) MB")
        vram.lastItem?.representedObject = v
    }
    if let v = item.videoMemory { vram.selectItem(at: max(0, vram.indexOfItem(withRepresentedObject: v))) }
    let ram = NSPopUpButton()
    ram.addItems(withTitles: stride(from: 512, through: 2048, by: 64).map(String.init))
    ram.selectItem(withTitle: String(item.ram))
    let display = NSPopUpButton()
    display.addItems(withTitles: displayModes.map(displayName))
    display.selectItem(at: displayModes.firstIndex(of: item.display ?? "screen") ?? 0)
    let profile = ProfilePopUp()
    profile.addItems(withTitles: ["Recommended (Window)", "Recommended (Full Screen)", "Custom"])
    profile.selectItem(at: displayProfiles.firstIndex(of: item.displayProfile) ?? 0)
    profile.toolTip = "Window: the widest window that fits this screen. Full Screen: its own desktop. Both pick the size "
        + "and scale for the system and card, sharp at whole scales. Custom: the display mode below, full screen."
    profile.custom = display
    profile.target = profile
    profile.action = #selector(ProfilePopUp.changed)
    profile.changed()
    /* With a second display connected: which one it shows on (the main one: where Ptolemy is). */
    let screen = NSPopUpButton()
    screen.addItems(withTitles: NSScreen.screens.map { $0.localizedName })
    screen.selectItem(withTitle: item.screenName ?? NSScreen.main?.localizedName ?? "")
    let upscale = NSButton(checkboxWithTitle: "Smooth Scaling (MetalFX)", target: nil, action: nil)
    upscale.state = item.upscale ?? true ? .on : .off
    let scale = NSPopUpButton()
    scale.addItems(withTitles: renderScales.map { $0 == "1" ? "As the System Draws" : "\($0)× Sharper" })
    scale.selectItem(at: renderScales.firstIndex(of: item.renderScale ?? defaultRenderScale) ?? 0)
    /* Internet: the machine's own NAT, with DHCP and DNS from Ptolemy. Private LAN: one network for every machine set
     * so, with no DHCP, DNS or way out but what a machine on it serves (Mac OS X Server's DHCP and DNS, say). */
    let network = NSPopUpButton()
    network.addItems(withTitles: ["Internet (Ptolemy gives the address)", "Private LAN between machines"])
    network.selectItem(at: item.privateLAN ? 1 : 0)
    network.toolTip = "Private LAN: every machine set to it is on one network. Nothing there gives addresses: set the "
        + "server's address by hand and turn on its DHCP and DNS. The Internet is reached through the server, which "
        + "takes 10.77.0.15 as a second address (router 10.77.0.2) and shares it with natd."
    let disk = NSTextField(string: String(item.diskGiB))
    disk.widthAnchor.constraint(equalToConstant: 64).isActive = true
    func head(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.alignment = .right
        return l
    }
    let note = NSTextField(labelWithString: "GB (it can only grow, up to \(max(maxDiskGiB(item.installerIdentity), item.diskGiB)))")
    note.textColor = .secondaryLabelColor
    let size = NSStackView(views: [disk, note])
    size.spacing = 6
    let mb = NSTextField(labelWithString: "MB")
    mb.textColor = .secondaryLabelColor
    let memory = NSStackView(views: [ram, mb])
    memory.spacing = 6
    let grid = NSGridView(views: [
        [head("Profile:"), profile], [head("Show On:"), screen], [head("Processor:"), cpu], [head("Graphics:"), gpu],
        [head("Video Memory:"), vram], [head("Memory:"), memory], [head("Display:"), display], [head("Picture:"), upscale],
        [head("3D Graphics:"), scale],
        [head("Network:"), network],
        [head("Disk:"), size],
    ])
    grid.rowSpacing = 10
    grid.columnSpacing = 8
    grid.column(at: 0).xPlacement = .trailing
    grid.rowAlignment = .firstBaseline
    grid.row(at: 1).isHidden = NSScreen.screens.count < 2
    grid.row(at: 4).isHidden = vramChoices(item).isEmpty  // Video Memory
    grid.frame = NSRect(origin: .zero, size: grid.fittingSize)
    profile.setAccessibilityLabel("Display profile")
    screen.setAccessibilityLabel("The Mac display the machine shows on")
    cpu.setAccessibilityLabel("Processor")
    gpu.setAccessibilityLabel("Graphics card")
    vram.setAccessibilityLabel("Video memory of the graphics card in megabytes")
    ram.setAccessibilityLabel("Memory in megabytes")
    disk.setAccessibilityLabel("Disk size in gigabytes")
    display.setAccessibilityLabel("Display mode at startup")
    upscale.setAccessibilityLabel("Smooth a picture shown larger than the guest draws it, with MetalFX")
    scale.setAccessibilityLabel("How much larger than the system asks its 3D graphics are drawn")
    network.setAccessibilityLabel("Network: the Internet, or the private network between machines")
    alert.accessoryView = grid
    return (alert, profile, screen, cpu, gpu, vram, ram, disk, display, upscale, scale, network)
}

/* The menu bar: the commands of the window with their shortcuts, and the standard application, edit, view and window menus. */
func mainMenu(target: AnyObject) -> NSMenu {
    func item(_ title: String, _ action: Selector?, _ key: String = "", _ mask: NSEvent.ModifierFlags = .command, to: AnyObject? = nil)
        -> NSMenuItem
    {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = mask
        i.target = to
        return i
    }
    func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let top = NSMenuItem()
        top.title = title
        top.submenu = NSMenu(title: title)
        items.forEach { top.submenu?.addItem($0) }
        return top
    }
    func command(_ title: String, _ name: String) -> NSMenuItem {
        let i = item(title, #selector(PtolemyApp.machineCommand(_:)), to: target)
        i.representedObject = name
        return i
    }
    let recent = NSMenuItem(title: "Recent Disk Images", action: nil, keyEquivalent: "")
    recent.submenu = NSMenu(title: "Recent Disk Images")
    recent.submenu?.delegate = target as? NSMenuDelegate  // PtolemyApp fills it as it opens
    let bar = NSMenu()
    bar.addItem(
        menu(
            "Ptolemy",
            [
                item("About Ptolemy", #selector(PtolemyApp.about), to: target), .separator(),
                item("Settings…", #selector(PtolemyApp.settings), ",", to: target), .separator(),
                item("Hide Ptolemy", #selector(NSApplication.hide(_:)), "h"),
                item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
                item("Show All", #selector(NSApplication.unhideAllApplications(_:))), .separator(),
                item("Quit Ptolemy", #selector(NSApplication.terminate(_:)), "q"),
            ]))
    bar.addItem(
        menu(
            "File",
            [
                item("New Machine…", #selector(PtolemyApp.newMachine), "n", to: target),
                item("Duplicate", #selector(PtolemyApp.duplicate), "d", to: target), .separator(),
                item("Show in Finder", #selector(PtolemyApp.reveal), "r", [.command, .shift], to: target),
                item("Machines Folder…", #selector(PtolemyApp.machinesFolder), to: target),
                item("Move to Trash…", #selector(PtolemyApp.remove), "\u{8}", to: target), .separator(),
                item("Close", #selector(NSWindow.performClose(_:)), "w"),
            ]))
    bar.addItem(
        menu(
            "Edit",
            [
                item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "z", [.command, .shift]),
                .separator(), item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"),
                item("Paste", #selector(NSText.paste(_:)), "v"),
                item("Select All", #selector(NSText.selectAll(_:)), "a"),
            ]))
    bar.addItem(
        menu(
            "Machine",
            [
                item("Start", #selector(PtolemyApp.primaryAction), "r", to: target), .separator(),
                // The running machine's own commands (owner 6.12): its window may be in full screen on another desktop,
                // where the menu bar is the guest's. Each item carries the engine's command (guest_window_macos.m).
                command("Show the Machine", "show"), command("Pause or Resume", "pause"), command("Restart", "reset"),
                command("Shut Down", "shutdown"), .separator(), command("Insert Disk Image…", "insert"), recent,
                command("Eject CD/DVD", "eject-cd"), command("Eject Disk Image", "eject-disk"), .separator(),
                command("Send Files to the Machine…", "files"), command("Get Files from the Machine", "export"),
                .separator(), command("Full Screen On or Off", "fullscreen"), command("Move to Other Display", "display"),
                command("Take Screenshot", "screenshot"), command("Mute or Unmute Sound", "mute"),
            ]))
    bar.addItem(
        menu(
            "View",
            [
                item("Show Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]),
                item("Show Toolbar", #selector(NSWindow.toggleToolbarShown(_:)), "t", [.command, .option]), .separator(),
                item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
            ]))
    let windows = menu(
        "Window",
        [item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), item("Zoom", #selector(NSWindow.performZoom(_:)))])
    bar.addItem(windows)
    NSApp.windowsMenu = windows.submenu
    let help = menu(
        "Help",
        [
            item("Web Pages in Older Systems", #selector(PtolemyApp.aboutWeb), to: target), .separator(),
            item("Report a Problem…", #selector(PtolemyApp.report), to: target),
            item("Show Session Logs", #selector(PtolemyApp.logs), to: target),
        ])
    bar.addItem(help)
    NSApp.helpMenu = help.submenu
    return bar
}
