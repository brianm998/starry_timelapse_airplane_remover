import SwiftUI
import StarCore
import Combine
import StarCppBridge
import logging

/// What an `OutlierGroupViewModel` is made from: everything that has to be awaited, so that a
/// frame's views can all be made in one step on the main actor.
struct OutlierGroupViewParts: Sendable {
    let group: OutlierGroup
    let image: CGImage
    let removeObserver: OutlierRemovalObserver

    /// Leaves `group` reporting to `removeObserver`, which holds its decision as it is now.  A group
    /// keeps the one observer it has, so an overtaken load can't take it away from the views shown.
    init(group: OutlierGroup, image: CGImage) async {
        self.group = group
        self.image = image
        let observer = await group.removeObserver(orSetting: await OutlierRemovalObserver())
        await observer.set(shouldRemove: await group.shouldRemove())
        self.removeObserver = observer
    }
}

// the view model for a single outlier group

@MainActor @Observable
class OutlierGroupViewModel: Identifiable {

    // XXX make the UI use this to see changes in paintability
    var removeObserver: OutlierRemovalObserver
    
    init(viewModel: FrameViewModel, parts: OutlierGroupViewParts) {
        self.viewModel = viewModel
        self.group = parts.group
        self.name = parts.group.id
        self.bounds = parts.group.bounds
        self.image = NSImage(cgImage: parts.image,
                             size: CGSize(width: parts.image.width, height: parts.image.height))
        self.removeObserver = parts.removeObserver
    }

    let id = UUID()
    
    private var _line: Line?

    public var lineLoaded = false
    
    var line: Line? {

        if !lineLoaded {        // lazy load in the background, can take awhile
            Task.detached {
                if let line = await self.group.line() {
                    await MainActor.run {
                        self._line = line
                        self.lineIsLoading = false
                        self.hasLine = false
                    }
                } else {
                    await MainActor.run {
                        self.lineIsLoading = false
                    }
                }
            }
        }
        
        return _line
    }

    var hasLine = false
    var lineIsLoading = true
    
    var pointsForLineOnBounds: [CGPoint] {
        if let line {
            let zeroCentered = self.group.bounds.zeroCentered
            let points = zeroCentered.allIntersections(with: line.standardLine)
            return points.map { CGPoint(x: $0.x, y: $0.y) }
        }
        return []
    }
    
    deinit {
     // let group = self.group
    //  Task { await group.set(shouldRemoveDidChange: nil) }
    }
    
    weak var viewModel: FrameViewModel?
    
    var arrowSelected = false // hovered over on frame view

    var isSelected = false // selected for the details view

//    var willRemove: Bool?

    let group: OutlierGroup
    let name: UInt16
    let bounds: BoundingBox
    let image: NSImage

    func selectArrow(_ selected: Bool) {
        arrowSelected = selected
        Task {
            if selected {
                await MainActor.run {
                    if let viewModel,
                       let outlierViewModels = viewModel.outlierViews
                    {
                        // deselect all others first
                        for outlierViewModel in outlierViewModels {
                            if outlierViewModel.name != name,
                               outlierViewModel.arrowSelected
                            {
                                outlierViewModel.arrowSelected = false
                            }
                        }
                    }
                }
            }
        }
    }

    var willRemove: Bool? {
        if let will_paint = self.removeObserver.shouldRemove {
            return will_paint.willRemove 
        } else {
            return nil          // don't know
        }
    }
    
    var groupColor: Color {
        if isSelected { return .orange }

        if let will_paint = self.removeObserver.shouldRemove {
          if will_paint.willRemove {
                return .red
            } else {
                return .green
            }
        } else {
            return .blue
        }
    }
    
    var arrowColor: Color {
        if isSelected { return .blue }
        
        if let will_paint = self.removeObserver.shouldRemove {
            if self.arrowSelected {            
                if will_paint.willRemove {
                    return .red
                } else {
                    return .green
                }
            } else {
                return .white
            }
        } else {
            if self.arrowSelected {            
                return .red
            } else {
                return .blue
            }
        }
    }
}
