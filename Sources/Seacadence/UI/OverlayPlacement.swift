import AppKit

struct OverlayScreen {
    let id: CGDirectDisplayID
    let frame: CGRect
    let visibleFrame: CGRect

    @MainActor static var available: [Self] {
        var screens = NSScreen.screens
        if let main = NSScreen.main, let index = screens.firstIndex(of: main) {
            screens.swapAt(0, index)
        }
        return screens.map { screen in
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            return Self(id: number?.uint32Value ?? 0, frame: screen.frame, visibleFrame: screen.visibleFrame)
        }
    }
}

struct OverlayPlacement: Codable, Equatable {
    private static let key = "recordingOverlayPlacement"
    private var screenID: CGDirectDisplayID?
    // Fraction of the space left after fitting the panel. A bar parked against
    // an edge stays there when the display or the contents change size.
    private var position = CGPoint(x: 0.5, y: 0)
    private var preferredSize: CGSize?

    static func load(from store: UserDefaults) -> Self {
        guard let data = store.data(forKey: key),
              let saved = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return saved
    }

    func save(to store: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { store.set(data, forKey: Self.key) }
    }

    func screen(in screens: [OverlayScreen]) -> OverlayScreen? {
        screens.first { $0.id == screenID } ?? screens.first
    }

    mutating func remember(_ frame: CGRect, on screen: OverlayScreen, resized: Bool) {
        let area = screen.visibleFrame
        screenID = screen.id
        position.x = (frame.minX - area.minX) / max(1, area.width - frame.width)
        position.y = (frame.minY - area.minY) / max(1, area.height - frame.height)
        if resized { preferredSize = frame.size }
    }

    func frame(for base: CGSize, on screen: OverlayScreen, recording: Bool, minimum: CGSize? = nil) -> CGRect {
        let area = screen.visibleFrame
        let size = recording ? Self.size(preferredSize ?? base, minimum: minimum ?? base) : base
        let x = area.minX + position.x * (area.width - size.width)
        let y = area.minY + (screenID == nil ? 28 : position.y * (area.height - size.height))
        return Self.fit(CGRect(origin: CGPoint(x: x, y: y), size: size), in: area)
    }

    fileprivate static func size(_ proposed: CGSize, minimum: CGSize) -> CGSize {
        CGSize(width: min(640, max(minimum.width, proposed.width.rounded())),
               height: min(104, max(minimum.height, proposed.height.rounded())))
    }

    fileprivate static func fit(_ frame: CGRect, in area: CGRect) -> CGRect {
        let width = min(frame.width, area.width)
        let height = min(frame.height, area.height)
        return CGRect(x: max(area.minX, min(frame.minX.rounded(), area.maxX - width)),
                      y: max(area.minY, min(frame.minY.rounded(), area.maxY - height)),
                      width: width, height: height)
    }
}

struct OverlayDrag {
    static let grip: CGFloat = 24
    let initial: CGRect
    let start: CGPoint

    var resizing: Bool {
        start.x >= initial.maxX - Self.grip && start.y <= initial.minY + Self.grip
    }

    func screen(at point: CGPoint, in screens: [OverlayScreen]) -> OverlayScreen? {
        let center = CGPoint(x: initial.midX, y: initial.midY)
        let original = screens.first { $0.frame.contains(center) } ?? screens.first
        if resizing { return original }
        return screens.first { $0.frame.contains(point) } ?? original
    }

    func frame(at point: CGPoint, on screen: OverlayScreen, minimum: CGSize) -> CGRect {
        let dx = point.x - start.x
        let dy = point.y - start.y
        var frame = initial.offsetBy(dx: dx, dy: dy)
        if resizing {
            let proposed = CGSize(width: initial.width + dx, height: initial.height - dy)
            let size = OverlayPlacement.size(proposed, minimum: minimum)
            frame = CGRect(origin: CGPoint(x: initial.minX, y: initial.maxY - size.height), size: size)
        }
        return OverlayPlacement.fit(frame, in: screen.visibleFrame)
    }
}
