import SwiftUI
import StarCore
import logging


enum StartupState {
    case horizon                // does this sequence have a horizon?
    case moving                 // is the camera moving?
    case selectHorizon          // static + horizon: ask user to paint it themselves
    case selectMovingHorizons   // moving + horizon: ask how many horizons to define
    case removal                // what kind of removal is desired?
}

/// A subdued "go to the previous question" control, shown on every startup screen after the
/// first. Lets the user correct an earlier answer (e.g. horizon or moving) without restarting
/// star — mirrors the escape hatch the horizon painter's own Cancel button already provides.
struct StartupBackButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left")
                Text(localized("ui.back"))
            }
              .font(.title2)
              .foregroundColor(.white)
              .opacity(0.8)
        }
          .buttonStyle(PlainButtonStyle())
          .accessibilityIdentifier("startup.back")
    }
}


/// One answer drawn as a picture over its word. The tables below drive the three question views and their tests.
struct StartupPictureChoice {
    let id: String
    let art: StarArt
    let labelKey: String

    /// Does this video include a horizon? [No, Yes]
    static let horizon = [
        StartupPictureChoice(id: "startup.horizon.no", art: .skyOnly, labelKey: "ui.no"),
        StartupPictureChoice(id: "startup.horizon.yes", art: .skyAndGround, labelKey: "ui.yes"),
    ]
    /// Was the camera moving? [Static, Moving]
    static let camera = [
        StartupPictureChoice(id: "startup.moving.static", art: .cameraStatic, labelKey: "ui.static"),
        StartupPictureChoice(id: "startup.moving.moving", art: .cameraMoving, labelKey: "ui.moving"),
    ]
    /// Select the horizon yourself? [No, Yes]
    static let selectHorizon = [
        StartupPictureChoice(id: "startup.selecthorizon.no", art: .horizonAuto, labelKey: "ui.no"),
        StartupPictureChoice(id: "startup.selecthorizon.yes", art: .horizonBrush, labelKey: "ui.yes"),
    ]
}

/// The picture-over-word button. The accessibility id sits on the Button itself, which the UI features click.
struct PictureChoiceButton: View {
    /// The longer side of the picture. The question sits in the middle pane between the two side panels
    /// (about 530 pt in a 1024 pt window), so two pictures, the Back button and Advanced have to fit in a row:
    /// at the art's own 260 pt the row overflowed and squeezed the Advanced button to zero width, unclickable.
    static let artSide: CGFloat = 150

    let choice: StartupPictureChoice
    let action: () -> Void
    @State private var hovering = false
    @FocusState private var focused: Bool
    @State private var keyboard = PictureChoiceKeyboard.shared

    /// Hover always outlines a choice; keyboard focus does so only once a key has been pressed, because
    /// `.focusable()` hands the first button focus on appear and that must not look like a pre-selected answer.
    static func outlineVisible(hovering: Bool, focused: Bool, keyboardNavigated: Bool) -> Bool {
        hovering || (focused && keyboardNavigated)
    }

    init(_ choice: StartupPictureChoice, action: @escaping () -> Void) {
        self.choice = choice
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ArtImage(choice.art, fitting: PictureChoiceButton.artSide)
                Text(localized(choice.labelKey))
                  .font(.title)
                  .foregroundColor(.white)
            }
              .padding(8)
              .overlay(
                RoundedRectangle(cornerRadius: 12)
                  .stroke(Color.white, lineWidth: 2)
                  .opacity(PictureChoiceButton.outlineVisible(hovering: hovering, focused: focused, keyboardNavigated: keyboard.navigated) ? 0.9 : 0)
              )
              .contentShape(Rectangle())
        }
          .buttonStyle(PlainButtonStyle())
          .focusable()
          .focusEffectDisabled()
          .focused($focused)
          .onHover { hovering = $0 }
          .onAppear { keyboard.navigated = false }
          .onKeyPress(phases: .down) { _ in
              keyboard.navigated = true
              return .ignored
          }
          .fixedSize(horizontal: true, vertical: true)
          .accessibilityIdentifier(choice.id)
    }
}

/// Whether the user has pressed a key since the current question appeared; shared by both buttons of a question,
/// since Tab is pressed in one and moves focus to the other.
@Observable
final class PictureChoiceKeyboard {
    @MainActor static let shared = PictureChoiceKeyboard()
    var navigated = false
}


struct StartupView: View {
    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel

    var body: some View {
        @Bindable var viewModel = viewModel
        VStack(spacing: 0) {
            ZStack {
                switch viewModel.startupState {
                case .horizon:
                    HorizonView(state: $viewModel.startupState)
                case .moving:
                    MovingView(state: $viewModel.startupState)
                case .selectHorizon:
                    SelectHorizonView(state: $viewModel.startupState)
                case .selectMovingHorizons:
                    SelectMovingHorizonsView(state: $viewModel.startupState)
                case .removal:
                    RemovalView(state: $viewModel.startupState)
                }
            }
            .animation(.easeInOut(duration: 0.35), value: viewModel.startupState)
        }
          .padding(20)
          .background(Color.starDialogBackground)
    }
}

/// The footage's own first frame under a question, so it can be answered by looking.  Draws nothing until frame 0 has a file.
struct FirstFramePreview: View {
    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel

    var body: some View {
        if let frame = viewModel.frames.first {
            FirstFramePicture(frame: frame)
        }
    }
}

private struct FirstFramePicture: View {
    let frame: FrameViewModel

    var body: some View {
        // reading existingImages makes this redraw when the preview arrives
        let _ = frame.existingImages
        let accessor = frame.frame?.imageAccessor
        let preview = accessor?.nameForImage(frameIndex: frame.frameIndex, ofType: .original, atSize: .preview)
        let original = accessor?.nameForImage(frameIndex: frame.frameIndex, ofType: .original, atSize: .original)
        if let shownPath = preview ?? original {
            LoaderPicture(path: shownPath, fallbackPath: original, reloadToken: frame.reloadID)
              .aspectRatio(contentMode: .fit)
              .frame(width: 320)
              .clipShape(RoundedRectangle(cornerRadius: 6))
              .accessibilityIdentifier("startup.firstframe")
        }
    }
}

struct HorizonView: View {
    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel
    @Binding fileprivate var state: StartupState

    var body: some View {
        VStack {
            Text(localized("ui.does_this_video_include_a_horizon"))
              .font(.largeTitle)
              .foregroundColor(.white)
            FirstFramePreview()
            Space(height: 10)
            HStack {
                Spacer()
                PictureChoiceButton(StartupPictureChoice.horizon[0]) {
                    self.state = .moving
                    viewModel.horizonDetectionEnabled = false
                }

                Space(width: 20)

                PictureChoiceButton(StartupPictureChoice.horizon[1]) {
                    self.state = .moving
                    viewModel.horizonDetectionEnabled = true
                }
                Spacer()
                
                Button {
                    withAnimation {
                        viewModel.shouldShowProcessingSettings = true
                        viewModel.shouldShowInitialInstructions = false
                    }
                } label: {
                    VStack {
                        Text("⚙")
                          .font(.system(size: 40))
                          .foregroundColor(.white)
                          .opacity(0.8)
                          .help(localized("ui.show_advanced_settings"))
                        Text(localized("ui.advanced"))
                          .foregroundColor(.white)
                          .opacity(0.8)
                    }
                }
                  .buttonStyle(PlainButtonStyle())
                  .fixedSize()
                  .layoutPriority(1)
                  .accessibilityIdentifier("startup.advanced")
            }
        }
    }
}

struct MovingView: View {
    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel
    @Binding fileprivate var state: StartupState

    var body: some View {
        VStack {
            Text(localized("ui.was_the_camera_moving_during_this_video"))
              .font(.largeTitle)
              .foregroundColor(.white)
            Space(height: 5)
            Text(localized("ui.or"))
              .font(.largeTitle)
              .foregroundColor(.white)
            Space(height: 5)
            Text(localized("ui.was_it_stationary_on_a_tripod_the_entire"))
              .font(.largeTitle)
              .foregroundColor(.white)
            FirstFramePreview()
            Space(height: 10)
            HStack {
                StartupBackButton { self.state = .horizon }
                Spacer()
                PictureChoiceButton(StartupPictureChoice.camera[0]) {
                    viewModel.cameraMotion = .fixed
                    if viewModel.horizonDetectionEnabled {
                        self.state = .selectHorizon
                    } else {
                        self.state = .removal
                    }
                }

                Space(width: 20)

                PictureChoiceButton(StartupPictureChoice.camera[1]) {
                    viewModel.cameraMotion = .moving
                    if viewModel.horizonDetectionEnabled {
                        self.state = .selectMovingHorizons
                    } else {
                        self.state = .removal
                    }
                }
                Spacer()
                
                Button {
                    withAnimation {
                        viewModel.shouldShowProcessingSettings = true
                        viewModel.shouldShowInitialInstructions = false
                    }
                } label: {
                    VStack {
                        Text("⚙")
                          .font(.system(size: 40))
                          .foregroundColor(.white)
                          .opacity(0.8)
                          .help(localized("ui.show_advanced_settings"))
                        Text(localized("ui.advanced"))
                          .foregroundColor(.white)
                          .opacity(0.8)
                    }
                }
                  .buttonStyle(PlainButtonStyle())
                  .fixedSize()
                  .layoutPriority(1)
                  .accessibilityIdentifier("startup.advanced")
            }
        }
    }
}

struct SelectMovingHorizonsView: View {
    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel
    @Binding fileprivate var state: StartupState

    // placeholder only: onAppear replaces it with the count preferred for this sequence
    @State private var horizonCount: Int = 3

    private var maxCount: Int { max(1, viewModel.imageSequenceSize) }

    var body: some View {
        VStack {
            Text(localized("ui.do_you_want_to_select_the_horizons_yourself"))
              .font(.largeTitle)
              .foregroundColor(.white)
            Space(height: 10)
            Text(localized("ui.star_allows_you_to_tell_it_where_the_horizon_2"))
              .font(.body)
              .foregroundColor(.white)
            Space(height: 10)
            ArtImage(.horizonKeyframes)
            Space(height: 10)
            HStack {
                StartupBackButton { self.state = .moving }
                Spacer()
                Button {
                    self.state = .removal
                } label: {
                    Text(localized("ui.no"))
                      .font(.title)
                      .foregroundColor(.black)
                      .padding(10)
                      .background(
                        RoundedRectangle(cornerRadius: 20)
                          .fill(.white)
                      )
                }
                  .fixedSize(horizontal: true, vertical: true)
                  .buttonStyle(PlainButtonStyle())
                  .accessibilityIdentifier("startup.selectmovinghorizons.no")

                Space(width: 30)

                VStack(spacing: 10) {
                    Stepper(
                        horizonCount == 1
                          ? localized("ui.define_n_horizons_one")
                          : localized("ui.define_n_horizons", horizonCount),
                        // not $horizonCount: only a change the user makes goes through this
                        // setter, so the preference is not rewritten by the initial suggestion
                        value: Binding(get: { horizonCount },
                                       set: { newCount in
                                           horizonCount = newCount
                                           viewModel.recordMovingHorizonCount(newCount)
                                       }),
                        in: 1...maxCount
                    )
                    .foregroundColor(.white)
                    .font(.title2)

                    Button {
                        viewModel.startMovingHorizonStartupFlow(count: horizonCount)
                    } label: {
                        Text(horizonCount == 1
                               ? localized("ui.select_n_horizons_one")
                               : localized("ui.select_n_horizons", horizonCount))
                          .font(.title)
                          .foregroundColor(.white)
                          .padding(10)
                          .background(
                            RoundedRectangle(cornerRadius: 20)
                              .fill(Color.blue.opacity(0.7))
                          )
                    }
                      .buttonStyle(PlainButtonStyle())
                      .fixedSize(horizontal: true, vertical: true)
                }

                Spacer()
            }
        }
        .onAppear {
            horizonCount = viewModel.preferredMovingHorizonCount
        }
    }
}

struct SelectHorizonView: View {
    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel
    @Binding fileprivate var state: StartupState

    var body: some View {
        VStack {
            Text(localized("ui.do_you_want_to_select_the_horizon_yourself"))
              .font(.largeTitle)
              .foregroundColor(.white)
            Space(height: 10)
            Text(localized("ui.star_allows_you_to_tell_it_where_the_horizon"))
              .font(.body)
              .foregroundColor(.white)
            Space(height: 10)
            HStack {
                StartupBackButton { self.state = .moving }
                Spacer()
                PictureChoiceButton(StartupPictureChoice.selectHorizon[0]) {
                    self.state = .removal
                }

                Space(width: 20)

                PictureChoiceButton(StartupPictureChoice.selectHorizon[1]) {
                    viewModel.startStaticHorizonStartupFlow()
                }
                Spacer()
            }
        }
    }
}

/// The tiles on the cleanup sheet, shared by the views and their tests.
enum CleanupTiles {
    static let modeSize: CGFloat = 64
    static let autoSelectiveSize: CGFloat = 40
    static let groundAlignmentSize: CGFloat = 48
    static let groundAlignment: StarArt = .groundAlignment

    /// The tile for a clean method's row (automatic with auto-selective is the switch's tile).
    static func tile(for method: CleanMethod) -> StarArt {
        switch method {
        case .selective: return .modeSelective
        case .automatic(let autoSelective): return autoSelective ? .modeAutoSelective : .modeAutomatic
        case .dirty: return .changeModeDirty
        }
    }
}

extension View {
    /// Draws `art` at the leading edge of this view, up to `side` pt wide and never taller than the view.
    /// The tile is an overlay, so it adds nothing to the row's height (the cleanup sheet already runs to
    /// the bottom of a 768 pt screen): it shrinks, aspect kept, when the text beside it is shorter.
    fileprivate func cleanupTile(_ art: StarArt, side: CGFloat, alignment: Alignment) -> some View {
        self
          .padding(.leading, side + 10)
          .overlay(alignment: alignment) {
              Image(art.rawValue)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: side)
                .accessibilityHidden(true)
          }
    }
}

/// One of the two top-level processing modes: a radio-style row with a short description beneath it.
private struct ModeChoice: View {
    let art: StarArt
    let title: String
    let description: String
    let selected: Bool
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                  .font(.title2)
                  .foregroundColor(.white)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                      .font(.title)
                      .foregroundColor(.white)
                    Text(description)
                      .font(.callout)
                      .foregroundColor(.white)
                      .opacity(0.8)
                      .fixedSize(horizontal: false, vertical: true)
                }
                  .cleanupTile(art, side: CleanupTiles.modeSize, alignment: .topLeading)
                Spacer(minLength: 0)
            }
              .padding(.vertical, 6)
              .contentShape(Rectangle())
        }
          .buttonStyle(PlainButtonStyle())
          .accessibilityIdentifier(identifier)
          .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct RemovalView: View {
    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel
    @Binding fileprivate var state: StartupState

    @State private var selectiveMode: Bool = false
    @State private var autoSelective: Bool = false
    @State private var groundAlignment: Bool = true

    /// The Speed vs. Sharpness sheet. Attached to this view, not to `BottomRightView`'s
    /// edit-mode branch: this view is itself that branch's sheet, and a sheet hung off the
    /// wrong mode silently does not show.
    @State private var showSpeedSheet: Bool = false

    private var cleanMethod: CleanMethod {
        if selectiveMode { return .selective }
        return .automatic(autoSelective)
    }

    /// Which question screen "Back" should return to — derived from the answers already given
    /// rather than a separate history stack, since they fully determine how this screen was
    /// reached (directly from `.moving`, or via one of the horizon selection screens).
    private var previousStartupState: StartupState {
        guard viewModel.horizonDetectionEnabled else { return .moving }
        return viewModel.cameraMotion == .fixed ? .selectHorizon : .selectMovingHorizons
    }

    var body: some View {
        VStack {
            // Back is the first row, not beside Start: on a 768pt screen this sheet runs past the bottom,
            // where the Dock's zone swallows clicks, and Back sat in it.
            HStack {
                StartupBackButton { self.state = self.previousStartupState }
                Spacer()
            }
              .padding(.bottom, -6)
            Text(localized("ui.startup_mode_title"))
              .font(.largeTitle)
              .foregroundColor(.white)
            Space(height: 10)
            // Group (flattened by the VStack, so spacing is unchanged) keeps the VStack within
            // ViewBuilder's 10-child limit.
            Group {
            Divider()

            ModeChoice(art: CleanupTiles.tile(for: .automatic(false)),
                       title: localized("ui.startup_mode_automatic"),
                       description: localized("ui.startup_mode_automatic_desc"),
                       selected: !selectiveMode,
                       identifier: "startup.removal.automatic") { selectiveMode = false }
            if !selectiveMode {
                HStack(alignment: .center, spacing: 10) {
                  VStack(alignment: .leading, spacing: 4) {
                    Toggle(localized("ui.startup_auto_selective_toggle"), isOn: $autoSelective)
                      .accessibilityIdentifier("startup.removal.autoselective")
                      .font(.title3)
                      .foregroundColor(.white)
                    Text(localized("ui.startup_auto_selective_desc"))
                      .font(.callout)
                      .foregroundColor(.white)
                      .opacity(0.8)
                      .fixedSize(horizontal: false, vertical: true)
                  }
                    .cleanupTile(CleanupTiles.tile(for: .automatic(true)), side: CleanupTiles.autoSelectiveSize, alignment: .leading)
                }
                  .padding(.leading, 34)
            }
            ModeChoice(art: CleanupTiles.tile(for: .selective),
                       title: localized("ui.startup_mode_selective"),
                       description: localized("ui.startup_mode_selective_desc"),
                       selected: selectiveMode,
                       identifier: "startup.removal.selective") { selectiveMode = true }
            }

            Divider()
            HStack(alignment: .center, spacing: 10) {
              VStack(alignment: .leading, spacing: 4) {
                Toggle(localized("ui.startup_ground_alignment_toggle"), isOn: $groundAlignment)
                  .accessibilityIdentifier("startup.removal.groundalignment")
                  .font(.title3)
                  .foregroundColor(.white)
                Text(localized("ui.startup_ground_alignment_desc"))
                  .font(.callout)
                  .foregroundColor(.white)
                  .opacity(0.8)
                  .fixedSize(horizontal: false, vertical: true)
              }
                .cleanupTile(CleanupTiles.groundAlignment, side: CleanupTiles.groundAlignmentSize, alignment: .leading)
            }
              .frame(maxWidth: .infinity, alignment: .leading)

            // One group with no spacing of its own: this VStack puts 8pt between every child, and
            // the Space()s that used to pad the row on top of that left Back (and Start) below
            // y 725 of a 768pt screen, in the Dock's zone, where a click is lost.
            VStack(spacing: 0) {
                Divider()
                KeypointDivisorSummaryRow(divisor: viewModel.alignmentKeypointDetectionDivisor) {
                    showSpeedSheet = true
                }
                  .padding(.vertical, 4)
                Divider()
            }

            HStack {
                Spacer()
                Button {
                    withAnimation {
                        viewModel.shouldShowInitialInstructions = false
                    }
                } label: {
                    Text(localized("ui.close"))
                      .font(.title)
                      .foregroundColor(.black)
                      .padding(10)
                      .background(
                        RoundedRectangle(cornerRadius: 20)
                          .fill(.white)
                      )
                }
                  .fixedSize(horizontal: true, vertical: true)
                  .buttonStyle(PlainButtonStyle())

                Space(width: 20)
                
                Button {
                    withAnimation {
                        viewModel.shouldShowInitialInstructions = false
                        viewModel.cleanMethod = self.cleanMethod
                        viewModel.allowEarthAlignment = groundAlignment
                        viewModel.processAll()
                    }
                } label: {
                    Text(localized("ui.start_processing"))
                      .font(.title)
                      .foregroundColor(.white)
                      .padding(10)
                      .background(
                        RoundedRectangle(cornerRadius: 20)
                          .fill(Color.blue.opacity(0.7))
                         
                      )
                }
                  .buttonStyle(PlainButtonStyle())
                  .accessibilityIdentifier("startup.removal.start")
                  .keyboardShortcut(.defaultAction)
                  .fixedSize(horizontal: true, vertical: true)
                Spacer()
                
                Button {
                    withAnimation {
                        viewModel.shouldShowProcessingSettings = true
                        viewModel.shouldShowInitialInstructions = false
                    }
                } label: {
                    VStack {
                        Text("⚙")
                          .font(.system(size: 40))
                          .foregroundColor(.white)
                          .opacity(0.8)
                          .help(localized("ui.show_advanced_settings"))
                        Text(localized("ui.advanced"))
                          .foregroundColor(.white)
                          .opacity(0.8)
                    }
                }
                  .buttonStyle(PlainButtonStyle())
                  .fixedSize()
                  .layoutPriority(1)
                  .accessibilityIdentifier("startup.advanced")
            }
        }
          .sheet(isPresented: $showSpeedSheet) {
              KeypointDivisorStartupView(initial: viewModel.alignmentKeypointDetectionDivisor,
                                         onCancel: { showSpeedSheet = false },
                                         onUpdate: { value in
                                             viewModel.alignmentKeypointDetectionDivisor = value
                                             showSpeedSheet = false
                                         })
          }
    }
}

