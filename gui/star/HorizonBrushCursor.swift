import SwiftUI

/// The horizon painter's brush cursor: an AppKit view that follows the mouse with a tracking area of
/// its own, and moves the ring, dot and label directly on each event.
///
/// It is apart from SwiftUI on purpose.  The ring used to be part of the marching-ants `Canvas`,
/// which is paused while nothing is painted, and on one Mac it then stayed still (or was never
/// shown) while the system cursor was hidden.  Nothing here waits for a redraw of anything else.

/// What the cursor looks like.  Sizes are screen points, whatever the zoom.
struct HorizonBrushCursorStyle: Equatable {
    var color: NSColor = .systemYellow
    var label: String = ""
    var screenRadius: CGFloat = 50
    /// Screen points per view point, as `ZoomableView` currently scales the painter.
    var zoomScale: CGFloat = 1
}

/// The views that can lie over the painter, under which the system cursor has to show.  A tracking
/// area ignores what is on top of it, so each of them marks itself with
/// `showsSystemCursorOverHorizonPainter()`, wherever in the app it is put up.
@MainActor
final class HorizonBrushCursorBlockers {
    static let shared = HorizonBrushCursorBlockers()

    let areas = NSHashTable<NSView>.weakObjects()
    let listeners = NSHashTable<HorizonBrushCursorView>.weakObjects()

    func covers(_ windowPoint: NSPoint, in window: NSWindow?) -> Bool {
        areas.allObjects.contains {
            $0.window === window && $0.convert($0.bounds, to: nil).contains(windowPoint)
        }
    }

    /// An area appeared or moved, maybe under a mouse that is not moving.  Looked at on the next
    /// turn of the run loop, when the layout that moved it is done.
    func areasChanged() {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.listeners.allObjects.forEach { $0.followPointerAgain() }
            }
        }
    }
}

/// What the rest of the painter holds on to: the tracking view, for a drag to move the ring.
@MainActor
final class HorizonBrushCursor {
    weak var view: HorizonBrushCursorView?
    let blockers: HorizonBrushCursorBlockers

    init(blockers: HorizonBrushCursorBlockers = .shared) {
        self.blockers = blockers
    }

    /// A drag sends no moves to a tracking area, so the paint gesture reports its position here,
    /// in the painter's own (top-left origin) coordinates.
    func drag(to location: CGPoint) {
        view?.follow(viewPoint: location)
    }
}

/// The tracking view.  It covers the painter and takes no events from it: clicks, drags, scrolls
/// and pinches all go to what is under it.
///
/// The system cursor is hidden exactly while the ring is following the mouse.
@MainActor
final class HorizonBrushCursorView: NSView {

    private let cursor: HorizonBrushCursor
    private let hideCursor: () -> Void
    private let unhideCursor: () -> Void
    private let pointer: ((HorizonBrushCursorView) -> NSPoint?)
    private let center: NotificationCenter

    /// The ring, dot and label, in a layer of their own.
    let ring = HorizonBrushRingView()

    /// Where the mouse is, in this view's coordinates, while the ring follows it.
    private(set) var position: CGPoint?
    private var observers: [NSObjectProtocol] = []

    var style = HorizonBrushCursorStyle() {
        didSet {
            guard style != oldValue else { return }
            ring.style = style
            placeRing()
        }
    }

    init(cursor: HorizonBrushCursor,
         hide: @escaping () -> Void = { NSCursor.hide() },
         unhide: @escaping () -> Void = { NSCursor.unhide() },
         pointer: @escaping (HorizonBrushCursorView) -> NSPoint? = { $0.window?.mouseLocationOutsideOfEventStream },
         center: NotificationCenter = .default)
    {
        self.cursor = cursor
        self.hideCursor = hide
        self.unhideCursor = unhide
        self.pointer = pointer
        self.center = center
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = false
        ring.isHidden = true
        addSubview(ring)
        cursor.view = self
        cursor.blockers.listeners.add(self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseMoved, .mouseEnteredAndExited, .enabledDuringMouseDrag,
                                                 .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
        followPointerAgain()
    }

    override func mouseEntered(with event: NSEvent) { follow(windowPoint: event.locationInWindow) }
    override func mouseMoved(with event: NSEvent) { follow(windowPoint: event.locationInWindow) }
    override func mouseDragged(with event: NSEvent) { follow(windowPoint: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { stopFollowing() }

    func follow(viewPoint: CGPoint) {
        follow(windowPoint: convert(viewPoint, to: nil))
    }

    private func follow(windowPoint: NSPoint) {
        let point = convert(windowPoint, from: nil)
        // Outside what can be seen of the painter, or under something lying over it.
        guard window != nil,
              visibleRect.intersection(bounds).contains(point),
              !cursor.blockers.covers(windowPoint, in: window)
        else {
            stopFollowing()
            return
        }
        if position == nil {
            hideCursor()
            ring.isHidden = false
        }
        position = point
        placeRing()
    }

    /// Unhides the system cursor, once for the one time it was hidden.
    func stopFollowing() {
        guard position != nil else { return }
        position = nil
        ring.isHidden = true
        unhideCursor()
    }

    /// A scroll, a zoom or an overlay changes what is under a mouse that has not moved.
    func followPointerAgain() {
        guard position != nil, let point = pointer(self) else { return }
        follow(windowPoint: point)
    }

    private func placeRing() {
        guard let position else { return }
        ring.place(at: position)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        observers.forEach(center.removeObserver)
        observers = []
        stopFollowing()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        observe(NSWindow.didResignKeyNotification, window) { $0.stopFollowing() }
        observe(NSApplication.didResignActiveNotification, nil) { $0.stopFollowing() }
        if let clip = enclosingScrollView?.contentView {
            observe(NSView.boundsDidChangeNotification, clip) { $0.followPointerAgain() }
        }
    }

    private func observe(_ name: Notification.Name,
                         _ object: AnyObject?,
                         _ action: @escaping @MainActor (HorizonBrushCursorView) -> Void)
    {
        observers.append(center.addObserver(forName: name, object: object, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self { action(self) }
            }
        })
    }
}

/// Draws the ring, dot and label once per style; following the mouse only moves it.
@MainActor
final class HorizonBrushRingView: NSView {

    var style = HorizonBrushCursorStyle() {
        didSet { needsDisplay = true }
    }

    /// The mouse position inside this view, in screen points.
    private(set) var hotSpot = CGPoint.zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    private var labelAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: style.color]
    }

    /// Gap between the ring and its label.
    private static let labelOffset: CGFloat = 6
    /// Room for the stroke outside the ring.
    private static let margin: CGFloat = 2

    /// Sizes this view around the style and puts its hot spot on `point` of the superview.
    func place(at point: CGPoint) {
        let zoom = max(0.01, style.zoomScale)
        let r = style.screenRadius
        let text = (style.label as NSString).size(withAttributes: labelAttributes)
        hotSpot = CGPoint(x: r + Self.margin, y: r + Self.labelOffset + ceil(text.height))
        // The label sits to the upper right of the ring.
        let size = CGSize(width: hotSpot.x + max(r + Self.margin, r + Self.labelOffset + ceil(text.width)),
                          height: hotSpot.y + r + Self.margin)
        let frame = CGRect(x: point.x - hotSpot.x / zoom, y: point.y - hotSpot.y / zoom,
                           width: size.width / zoom, height: size.height / zoom)
        if frame.size == self.frame.size, bounds.size == size {
            setFrameOrigin(frame.origin)
        } else {
            self.frame = frame
            setBoundsSize(size)
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = style.screenRadius
        let ring = NSBezierPath(ovalIn: CGRect(x: hotSpot.x - r, y: hotSpot.y - r, width: r * 2, height: r * 2))
        NSColor.black.withAlphaComponent(0.5).setStroke()
        ring.lineWidth = 3
        ring.stroke()
        style.color.setStroke()
        ring.lineWidth = 1.5
        ring.stroke()

        style.color.setFill()
        NSBezierPath(ovalIn: CGRect(x: hotSpot.x - 2, y: hotSpot.y - 2, width: 4, height: 4)).fill()

        let label = style.label as NSString
        let height = label.size(withAttributes: labelAttributes).height
        label.draw(at: CGPoint(x: hotSpot.x + r + Self.labelOffset,
                               y: hotSpot.y - r - Self.labelOffset - height),
                   withAttributes: labelAttributes)
    }
}

/// Puts the tracking view over the painter.
struct HorizonBrushCursorOverlay: NSViewRepresentable {
    let cursor: HorizonBrushCursor
    let style: HorizonBrushCursorStyle

    func makeNSView(context: Context) -> HorizonBrushCursorView {
        let view = HorizonBrushCursorView(cursor: cursor)
        view.style = style
        return view
    }

    func updateNSView(_ view: HorizonBrushCursorView, context: Context) {
        view.style = style
    }

    static func dismantleNSView(_ view: HorizonBrushCursorView, coordinator: ()) {
        view.stopFollowing()
    }
}

/// The area of a view lying over the painter.  It takes no events either.
struct HorizonBrushCursorBlocker: NSViewRepresentable {

    private final class Area: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            changed()
        }

        override func setFrameOrigin(_ newOrigin: NSPoint) {
            super.setFrameOrigin(newOrigin)
            changed()
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            changed()
        }

        private func changed() {
            HorizonBrushCursorBlockers.shared.areasChanged()
        }
    }

    func makeNSView(context: Context) -> NSView {
        let view = Area()
        HorizonBrushCursorBlockers.shared.areas.add(view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

extension View {
    /// Over this view the horizon painter's ring stands down and the system cursor shows.  Every
    /// view that can lie over the painter needs it.
    func showsSystemCursorOverHorizonPainter() -> some View {
        background(HorizonBrushCursorBlocker())
    }
}
