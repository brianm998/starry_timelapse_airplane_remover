
//
//  ZoomableModifier.swift
//  ZoomableView
//
//  Created by jasu on 2022/01/26.
//  Copyright (c) 2022 jasu All rights reserved.
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is furnished
//  to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in all
//  copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED,
//  INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A
//  PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT
//  HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF
//  CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE
//  OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
//

import SwiftUI

public struct OldZoomableModifier: ViewModifier {
    
    private enum ZoomState {
        case inactive
        case active(scale: CGFloat)
        
        var scale: CGFloat {
            switch self {
            case .active(let scale):
                return scale
            default: return 1.0
            }
        }
    }
    
    private var contentSize: CGSize
    private var min: CGFloat = 1.0
    private var max: CGFloat = 3.0
    private var showsIndicators: Bool = false
    
    @GestureState private var zoomState = ZoomState.inactive
    @Binding private var currentScale: CGFloat
    /// The AppKit side of the content, which knows where the click was and can scroll to it.
    @State private var anchor = ZoomAnchor()
    
    /**
     Initializes an `OldZoomableModifier`
     - parameter contentSize : The content size of the views.
     - parameter min : The minimum value that can be zoom out.
     - parameter max : The maximum value that can be zoom in.
     - parameter showsIndicators : A value that indicates whether the scroll view displays the scrollable component of the content offset, in a way that’s suitable for the platform.
     */
    public init(contentSize: CGSize,
                min: CGFloat = 1.0,
                max: CGFloat = 3.0,
                showsIndicators: Bool = false,
                currentScale: Binding<CGFloat>)
    {
        _currentScale = currentScale
        self.contentSize = contentSize
        self.min = min
        self.max = max
        self.showsIndicators = showsIndicators
    }
    
    var scale: CGFloat {
        return currentScale * zoomState.scale
    }

    public var zoomGesture: some Gesture {
        MagnificationGesture()
            .updating($zoomState) { value, state, transaction in
                state = .active(scale: value)
            }
            .onEnded { value in
                var new = self.currentScale * value
                if new <= min { new = min }
                if new >= max { new = max }
                self.currentScale = new
            }
    }
    
    /// Zooms to `new`, keeping what is under the pointer (`windowPoint`) where it is.  Without animation: the scroll has to
    /// follow the new size in the same step.
    private func zoom(to new: CGFloat, keeping windowPoint: CGPoint?) {
        guard new != currentScale else { return }
        anchor.hold(windowPoint)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { currentScale = new }
    }

    public var doubleClickGesture: some Gesture {
        TapGesture(count: 2).onEnded {
            zoom(to: FrameZoom.doubleClicked(currentScale, fit: min, max: max),
                 keeping: NSApp.currentEvent?.locationInWindow)
        }
    }

    public func body(content: Content) -> some View {
        ScrollView([.horizontal, .vertical], showsIndicators: showsIndicators) {
            content
              .frame(width: contentSize.width * scale, height: contentSize.height * scale, alignment: .center)
              .scaleEffect(scale, anchor: .center)
              .background(ZoomAnchorView(anchor: anchor) { notches, windowPoint in
                  zoom(to: FrameZoom.wheeled(currentScale, notches: notches, fit: min, max: max), keeping: windowPoint)
              })
              .simultaneousGesture(doubleClickGesture)
        }
        .simultaneousGesture(zoomGesture)
        .animation(.easeInOut, value: scale)
    }
}

/// Holds a point of the zoomed content still through a change of zoom.
@MainActor
final class ZoomAnchor {
    weak var view: ZoomAnchorNSView?

    func hold(_ windowPoint: CGPoint?) { view?.hold(windowPoint) }
}

private struct ZoomAnchorView: NSViewRepresentable {
    let anchor: ZoomAnchor
    /// Command and the scroll wheel: the notches turned, and where the pointer was.
    let onWheel: (CGFloat, CGPoint) -> Void

    func makeNSView(context: Context) -> ZoomAnchorNSView {
        let view = ZoomAnchorNSView()
        anchor.view = view
        view.onWheel = onWheel
        return view
    }

    func updateNSView(_ view: ZoomAnchorNSView, context: Context) {
        anchor.view = view
        view.onWheel = onWheel
    }
}

/// Lies behind the content at exactly its drawn size, so a point in it is a point of the picture whatever the zoom.
final class ZoomAnchorNSView: NSView {
    var onWheel: ((CGFloat, CGPoint) -> Void)?
    private var monitor: Any?
    /// The point to put back under the pointer once the content has its new size: a fraction of this view, and where in the window.
    private var held: (fraction: CGPoint, window: CGPoint)?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, self.takes(event) else { return event }
            let notches = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 10 : event.scrollingDeltaY
            if notches != 0 { self.onWheel?(notches, event.locationInWindow) }
            return nil
        }
    }

    /// A Command scroll over this view's scroll view, with no sheet over the window.
    private func takes(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command), let window, event.window === window,
              window.attachedSheet == nil, let scroll = enclosingScrollView else { return false }
        return scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil))
    }

    func hold(_ windowPoint: CGPoint?) {
        guard let windowPoint, bounds.width > 0, bounds.height > 0 else { return }
        let local = convert(windowPoint, from: nil)
        held = (CGPoint(x: local.x / bounds.width, y: local.y / bounds.height), windowPoint)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        // after the scroll view has laid its document out at the new size
        if held != nil { DispatchQueue.main.async { [weak self] in self?.restore() } }
    }

    func restore() {
        guard let held, let scroll = enclosingScrollView else { return }
        self.held = nil
        scroll.layoutSubtreeIfNeeded()
        let clip = scroll.contentView
        let now = clip.convert(convert(CGPoint(x: held.fraction.x * bounds.width, y: held.fraction.y * bounds.height), to: nil),
                               from: nil)
        let wanted = clip.convert(held.window, from: nil)
        var moved = clip.bounds
        moved.origin.x += now.x - wanted.x
        moved.origin.y += now.y - wanted.y
        clip.scroll(to: clip.constrainBoundsRect(moved).origin)
        scroll.reflectScrolledClipView(clip)
    }
}
