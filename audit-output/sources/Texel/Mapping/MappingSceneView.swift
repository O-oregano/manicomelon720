import GameController
import Observation
import SceneKit
import SwiftUI

/// What the player is pressing on the connected controller, for the text under the 3D view.
@Observable
final class ControllerGuideState {
    /// The kind of controller drawn on the modern side.
    var kind: ModernControllerKind = .generic
    /// A controller is connected (or a test hook pretends one is).
    var isConnected = false
    /// What the connected controller reports having.
    var capabilities = ControllerCapabilities()
    /// The modern button pressed most recently, while it is held.
    var pressed: ControllerPart?
    /// Draws this kind whatever is connected (the debug model gallery).
    var forcedKind: ModernControllerKind?
    /// The shown controller's key for its Controller model choice (`ControllerModelChoice`); nil when none is shown.
    var modelKey: String?
    /// What Texel recognised the shown controller as, and the model chosen for it instead (nil: Automatic). `kind` is
    /// the chosen one when there is one.
    var detectedKind = ModernControllerKind.generic
    var chosenKind: ModernControllerKind?
    /// What the camera frames: both controllers, or one of them up close.
    var focus = GuideFocus.both
    /// A stick pushed far enough to press console buttons (the N64's C buttons, or the d-pad of a console without a
    /// stick): what to say about it.
    var stickLine: String?
    /// What the player is choosing on the 3D controllers, if anything.
    var pick: GuidePick?
    /// A short note after a change ("✕ now presses B"), shown for a moment.
    var pickNote: String?
    /// Where the page's bottom controls (pickers, chips, panel) sit, in screen coordinates, so labels stay above them.
    var bottomBarFrame: CGRect?
    /// The connected controllers, one per player seat, and the seat whose controller is shown.
    var players: [GuidePlayer] = []
    var seat = 0
    /// The live tilt of the shown controller's sticks (GameController range, before tuning), for the stick tuner.
    var liveSticks: (left: SIMD2<Float>, right: SIMD2<Float>) = (.zero, .zero)
    /// Renders the shareable layout card.
    @ObservationIgnored var makeCard: (() -> UIImage?)?
    /// The first-run demo is playing.
    var demoPlaying = false
    /// Lets the guide's own buttons (Nothing, Cancel, Its click) act on the scene.
    @ObservationIgnored var perform: ((GuidePickCommand) -> Void)?
}

/// What the guide's camera frames.
enum GuideFocus: Hashable { case both, console, modern }

/// One connected controller and the player seat it has.
struct GuidePlayer: Hashable {
    var seat: Int
    var kind: ModernControllerKind
}

/// A tap on one controller waiting for its partner on the other.
enum GuidePick: Equatable {
    /// One of your buttons: which console button should it press?
    case button(GuideSource)
    /// One of your sticks: which console stick should it move?
    case stick(StickSide)
    /// A console button: which of your buttons should press it?
    case console(RetroPad)
    /// A console stick: which of your sticks should move it?
    case consoleStick(GuideStick)
}

/// The guide's buttons for a pending choice.
enum GuidePickCommand { case nothing, cancel, useClick, refocus, demo, tune }

/// The 3D guide: the console's own controller and the player's controller, side by side in landscape and one above the
/// other in portrait. Whatever the player presses lights up on both. Drag to rotate, two fingers to move, pinch to zoom;
/// the focus buttons frame one controller up close. Tap a button on the
/// player's controller (or press it), then the console button it should press.
struct MappingSceneView: UIViewRepresentable {
    let profile: MappingProfile
    @Binding var selection: GuideSource?
    let state: ControllerGuideState
    /// The parts of the view covered by the page's own bars and panels; labels stay out of them.
    var chrome = EdgeInsets()
    /// Changes can be saved (Pro); otherwise finishing a choice calls `onLocked`.
    var canEdit = true
    var onLocked: () -> Void = {}
    /// Draws the Saturn's 3D Control Pad instead of its Control Pad (the game is set to use it).
    var saturn3DPad = false
    /// The Wii controller the game is played with: its model is drawn, and buttons take its names.
    var wii = WiiController.nunchuk
    /// What opens Texel's menu with this profile; a button it takes from the game is tagged so.
    var menuTrigger = MenuTrigger.menuButton
    /// The console buttons that repeat while held (Game settings › Turbo buttons), as libretro joypad bits.
    var turbo: UInt32 = 0
    /// Turns turbo on or off for a console button (long press on the control that presses it).
    var onTurbo: ((RetroPad, Bool) -> Void)? = nil
    /// Opens the tuner for one of the player's sticks.
    var onTune: ((StickSide) -> Void)? = nil
    /// Makes one of the player's sticks move a console stick. Nil hides stick choices.
    var onStick: ((StickSide, GuideStick) -> Void)? = nil
    /// A phone held sideways: the controllers are framed with little to spare, and every button of the player's
    /// controller is named only while that controller is the one in focus.
    var sideways = false
    /// Points a control at a console button (nil: nothing); the last argument is the controls drawn, among which a
    /// displaced one trades places.
    let onAssign: (GuideSource, RetroPad?, [GuideSource]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> SCNView {
        let view = GuideSceneView()
        view.backgroundColor = .clear
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = false
        view.antialiasingMode = .multisampling4X
        // Match ProMotion screens, so turning the controllers keeps up with the finger.
        view.preferredFramesPerSecond = 120
        // Big screens (an open iPhone Duo) at 3x would shade over twice the pixels for no visible gain.
        view.contentScaleFactor = min(UIScreen.main.scale, 2)
        // Screen positions for the overlay are measured on SceneKit's render thread (see `capture`).
        view.delegate = context.coordinator
        #if DEBUG
        view.showsStatistics = ProcessInfo.processInfo.arguments.contains("-guideStats")
        #endif
        view.defaultCameraController.interactionMode = .orbitTurntable
        view.defaultCameraController.minimumVerticalAngle = -70
        view.defaultCameraController.maximumVerticalAngle = 70
        view.onLayout = { [weak coordinator = context.coordinator] size in coordinator?.layout(for: size) }
        context.coordinator.view = view
        context.coordinator.start()
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.delegate = context.coordinator
        view.addGestureRecognizer(tap)
        // SceneKit's own camera control turns with one finger and zooms with a pinch; two fingers slide the view, and a
        // double tap on empty space glides back to the starting view.
        for recognizer in view.gestureRecognizers ?? [] {
            if let builtIn = recognizer as? UIPanGestureRecognizer { builtIn.maximumNumberOfTouches = 1 }
            // SceneKit's pinch has no limit; correcting it afterwards made the view flicker at the limit, so zoom is ours.
            if recognizer is UIPinchGestureRecognizer { recognizer.isEnabled = false }
        }
        let zoom = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pinched(_:)))
        zoom.delegate = context.coordinator
        view.addGestureRecognizer(zoom)
        let slide = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.slid(_:)))
        slide.minimumNumberOfTouches = 2
        slide.maximumNumberOfTouches = 2
        slide.delegate = context.coordinator
        view.addGestureRecognizer(slide)
        let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.longPressed(_:)))
        hold.minimumPressDuration = 0.45
        hold.delegate = context.coordinator
        view.addGestureRecognizer(hold)
        // A long press is turbo, not a tap as well.
        tap.require(toFail: hold)
        let reset = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTapped(_:)))
        reset.numberOfTapsRequired = 2
        reset.delegate = context.coordinator
        view.addGestureRecognizer(reset)
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.framingChanged()
        context.coordinator.seatChanged(state.seat)
        context.coordinator.rebuildIfNeeded()
        context.coordinator.refresh()
        context.coordinator.applyFocus(state.focus)
    }

    static func dismantleUIView(_ view: SCNView, coordinator: Coordinator) {
        coordinator.stop()
    }

    /// Reports its size so the controllers can be laid out for portrait or landscape.
    final class GuideSceneView: SCNView {
        var onLayout: ((CGSize) -> Void)?
        private var lastSize = CGSize.zero
        override func layoutSubviews() {
            super.layoutSubviews()
            if bounds.size != lastSize, bounds.width > 1, bounds.height > 1 {
                lastSize = bounds.size
                onLayout?(bounds.size)
            }
        }
    }

    final class Coordinator: NSObject, SCNSceneRendererDelegate, UIGestureRecognizerDelegate {
        var parent: MappingSceneView
        weak var view: SCNView?

        private var scene = SCNScene()
        private let camera = SCNNode()
        private var console = ControllerModel(root: SCNNode())
        private var modern = ControllerModel(root: SCNNode())
        private var consoleHolder = SCNNode()
        private var modernHolder = SCNNode()
        /// Names and tags are drawn over the 3D view and laid out on screen every frame, so they follow the controllers
        /// as they turn and never cover each other or a controller's name.
        private let overlay = PassthroughView()
        private let consoleTitle = TagLabel(style: .title)
        private let modernTitle = TagLabel(style: .title)
        private let consoleTag = TagLabel(style: .accent)
        /// Thin lines from each side tag to its button.
        private let leaders = CAShapeLayer()
        /// The camera's last transform and when it last moved; tags fade out while the view turns.
        private var lastEye = simd_float4x4()
        private var lastMove: CFTimeInterval = 0
        private var appliedFocus = GuideFocus.both
        /// What the render thread measures each frame, prepared on the main thread when the scene is built.
        nonisolated(unsafe) private var plan: ProjectionPlan?
        nonisolated private let planLock = NSLock()
        /// The latest screen positions from the render thread, and whether the overlay needs laying out again.
        private var snapshot: ProjectionSnapshot?
        private var overlayDirty = true
        private var homeElevation: Float = 0.9
        private var homeDistance: Float = 10
        /// What the camera looks at (and turns about) when it frames both controllers.
        private var homeTarget = SCNVector3Zero
        /// The console part the accent tag names, and where the arc ends.
        private var consoleTagAnchor: SCNNode?
        private var link = SCNNode()
        private var builtFor: (GameSystem, ModernControllerKind, ControllerCapabilities)?
        private var builtSaturn3D = false
        private var builtWii = WiiController.nunchuk
        private var lastSize = CGSize.zero
        private var displayLink: CADisplayLink?

        /// Every lit part's node, to find the part a tap landed on.
        private var partOfNode: [ObjectIdentifier: ControllerPart] = [:]
        /// Materials of each part, with the emission each had before it was lit.
        private var partMaterials: [ControllerPart: [(SCNMaterial, Any?)]] = [:]
        /// Each part's outline: a coloured ring and a dark border outside it, drawn as slightly larger back faces.
        private var outlines: [ControllerPart: (nodes: [SCNNode], colour: SCNMaterial)] = [:]
        private var restPosition: [ControllerPart: SCNVector3] = [:]
        private var restOrientation: [ObjectIdentifier: simd_quatf] = [:]
        private var pressDepth: [ControllerPart: Float] = [:]
        private var tags: [GuideSource: TagLabel] = [:]
        /// Bounding boxes measured once per build. Measuring a whole controller walks every node, far too slow to do
        /// every frame for the overlay.
        private var boxes: [ObjectIdentifier: (SCNVector3, SCNVector3)] = [:]
        /// Markers drawn over parts that are underneath or on the back, and their materials.
        private var markers: [ControllerPart: SCNNode] = [:]
        private var markerMaterials: [ControllerPart: [(SCNMaterial, UIColor)]] = [:]
        private var hiddenSide: [ControllerPart: HiddenSide] = [:]
        /// How brightly each part glows: candidates while choosing, the chosen part, and what is held.
        private var litLevels: [ControllerPart: CGFloat] = [:]
        /// While choosing, what is assigned now glows amber (the candidates glow in the accent colour).
        private var currentParts: Set<ControllerPart> = []
        static let currentColor = UIColor(red: 1, green: 0.55, blue: 0.05, alpha: 1)

        /// Pushes each vertex out along its normal, for the outline hulls.
        static let hullShader = """
        #pragma arguments
        float texelHull;
        #pragma body
        _geometry.position.xyz += normalize(_geometry.normal) * texelHull;
        """

        /// Outline hulls for every piece of a part: a dark border and a coloured ring inside it. Only back faces are
        /// drawn, so the part itself shows through and only the rim around it is coloured. Hidden until the part lights.
        private func makeOutline(for node: SCNNode, modelWidth: Float) -> (nodes: [SCNNode], colour: SCNMaterial) {
            let colour = SCNMaterial()
            colour.lightingModel = .constant
            colour.cullMode = .front
            colour.shaderModifiers = [.geometry: Self.hullShader]
            let border = SCNMaterial()
            border.lightingModel = .constant
            border.cullMode = .front
            border.diffuse.contents = UIColor(red: 0.03, green: 0.04, blue: 0.08, alpha: 1)
            border.shaderModifiers = [.geometry: Self.hullShader]
            let (low, high) = node.boundingBox
            let extent = max(high.x - low.x, high.y - low.y, high.z - low.z)
            // At least a set share of the whole controller's width, so small keys (face buttons, d-pad arms) get a ring
            // as visible as a stick's.
            let ring = max(extent * 0.05, modelWidth * 0.009)
            colour.setValue(Float(ring), forKey: "texelHull")
            border.setValue(Float(ring * 1.7), forKey: "texelHull")
            var hulls: [SCNNode] = []
            var pieces: [SCNNode] = []
            // Invisible tap targets (no colour written) get no outline.
            node.enumerateHierarchy { child, _ in
                if let geometry = child.geometry, child.name != "outline",
                   geometry.materials.contains(where: { $0.colorBufferWriteMask != [] }) { pieces.append(child) }
            }
            for piece in pieces {
                guard let geometry = piece.geometry else { continue }
                for (material, order) in [(border, 4), (colour, 5)] {
                    let hull = geometry.copy() as! SCNGeometry
                    hull.materials = [material]
                    let hullNode = SCNNode(geometry: hull)
                    hullNode.renderingOrder = order
                    hullNode.castsShadow = false
                    hullNode.isHidden = true
                    hullNode.name = "outline"
                    piece.addChildNode(hullNode)
                    hulls.append(hullNode)
                }
            }
            return (hulls, colour)
        }

        /// Lights a part's silhouette edge (and tints its face a little) without hiding its own colour.
        static let rimShader = """
        #pragma arguments
        float texelRim;
        float3 texelRimColor;
        #pragma body
        float facing = saturate(dot(normalize(_surface.normal), normalize(_surface.view)));
        float rim = pow(1.0 - facing, 2.2);
        _output.color.rgb += texelRimColor * texelRim * (0.12 + 1.1 * rim);
        """
        private var pressedLast: Set<ControllerPart> = []
        /// The stick that is pressing a console button, and that button.
        private var stickPress: (side: StickSide, part: ControllerPart)?

        private let accent = UIColor(Theme.v)

        init(_ parent: MappingSceneView) { self.parent = parent }

        // MARK: Life cycle

        func start() {
            NotificationCenter.default.addObserver(self, selector: #selector(controllersChanged),
                                                   name: .GCControllerDidConnect, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(controllersChanged),
                                                   name: .GCControllerDidDisconnect, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(controllersChanged),
                                                   name: .GCControllerDidBecomeCurrent, object: nil)
            // A Controller model chosen in the guide's menu or in Settings redraws the controller at once.
            NotificationCenter.default.addObserver(self, selector: #selector(controllersChanged),
                                                   name: ControllerModelChoice.didChange, object: nil)
            if let view {
                overlay.frame = view.bounds
                overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                leaders.strokeColor = UIColor.white.withAlphaComponent(0.45).cgColor
                leaders.fillColor = UIColor.white.withAlphaComponent(0.8).cgColor
                leaders.lineWidth = 1
                overlay.layer.addSublayer(leaders)
                view.addSubview(overlay)
                for label in [consoleTitle, modernTitle, consoleTag] { overlay.addSubview(label) }
                consoleTag.isHidden = true
            }
            parent.state.perform = { [weak self] command in self?.perform(command) }
            parent.state.makeCard = { [weak self] in self?.renderCard() }
            controllersChanged()
            rebuildIfNeeded()
            let link = CADisplayLink(target: self, selector: #selector(tick))
            // Input polling and the overlay need 60 Hz; SceneKit draws the controllers at 120 Hz on its own thread.
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            displayLink = link
        }

        func stop() {
            // Hand the Home/Guide/PS key back to iOS.
            controller?.extendedGamepad?.buttonHome?.preferredSystemGestureState = .enabled
            displayLink?.invalidate()
            displayLink = nil
            NotificationCenter.default.removeObserver(self)
        }

        /// Connected gamepads in seat order (by player index, then connection order).
        private var gamepads: [GCController] {
            GCController.controllers().filter { $0.extendedGamepad != nil }
                .sorted { ($0.playerIndex.rawValue < 0 ? 99 : $0.playerIndex.rawValue) < ($1.playerIndex.rawValue < 0 ? 99 : $1.playerIndex.rawValue) }
        }

        /// The controller shown: the chosen player's, or the current one.
        private var controller: GCController? {
            let pads = gamepads
            if pads.count > 1, pads.indices.contains(parent.state.seat) { return pads[parent.state.seat] }
            return GCController.current.flatMap { $0.extendedGamepad == nil ? nil : $0 } ?? pads.first
        }

        @objc private func controllersChanged() {
            let state = parent.state
            if let forced = state.forcedKind {
                state.kind = forced
                state.modelKey = nil
                state.capabilities = ControllerCapabilities()
                rebuildIfNeeded()
                return
            }
            #if DEBUG
            if let kinds = TestHooks.players, !kinds.isEmpty {
                state.players = kinds.enumerated().map {
                    GuidePlayer(seat: $0.offset, kind: ControllerModelChoice.kind(detected: $0.element, key: ControllerModelChoice.simulatedKey(seat: $0.offset)))
                }
                if state.seat >= kinds.count { state.seat = 0 }
                showModel(detected: kinds[state.seat], key: ControllerModelChoice.simulatedKey(seat: state.seat))
                state.isConnected = true
                rebuildIfNeeded()
                return
            }
            if let forced = TestHooks.kind {
                showModel(detected: forced, key: ControllerModelChoice.simulatedKey())
                state.isConnected = true
                rebuildIfNeeded()
                return
            }
            #endif
            let players = gamepads.enumerated().map { GuidePlayer(seat: $0.offset, kind: ControllerModelChoice.kind(for: $0.element)) }
            if state.players != players { state.players = players }
            if state.seat >= max(1, players.count) { state.seat = 0 }
            state.isConnected = controller?.extendedGamepad != nil
            // While the guide is open, the Home/Guide/PS key lights up here instead of opening iOS's overlay.
            controller?.extendedGamepad?.buttonHome?.preferredSystemGestureState = .disabled
            showModel(detected: ModernControllerKind.detect(controller), key: controller.map(ControllerModelChoice.key(for:)))
            state.capabilities = ControllerCapabilities(controller)
            #if DEBUG
            if let controller {
                NSLog("texel-guide controller category=%@ vendor=%@ kind=%@ buttons=%@", controller.productCategory,
                      controller.vendorName ?? "-", state.kind.rawValue,
                      controller.physicalInputProfile.buttons.keys.sorted().joined(separator: ", "))
            }
            #endif
            rebuildIfNeeded()
        }

        /// Draws the model chosen for the shown controller (Settings › Controller model, or the guide's menu), or the
        /// detected one when it is on Automatic.
        private func showModel(detected: ModernControllerKind, key: String?) {
            let state = parent.state
            let chosen = ControllerModelChoice.chosen(forKey: key)
            if state.modelKey != key { state.modelKey = key }
            if state.detectedKind != detected { state.detectedKind = detected }
            if state.chosenKind != chosen { state.chosenKind = chosen }
            state.kind = chosen ?? detected
        }

        // MARK: Scene

        func rebuildIfNeeded() {
            let wanted = (parent.profile.system, parent.state.kind, parent.state.capabilities)
            guard builtFor?.0 != wanted.0 || builtFor?.1 != wanted.1 || builtFor?.2 != wanted.2 || builtSaturn3D != parent.saturn3DPad
                    || builtWii != parent.wii else { return }
            builtFor = wanted
            builtSaturn3D = parent.saturn3DPad
            builtWii = parent.wii
            buildScene()
            if lastSize != .zero { layout(for: lastSize) }
            refresh()
        }

        private func buildScene() {
            scene = SCNScene()
            partOfNode = [:]; partMaterials = [:]; restPosition = [:]; restOrientation = [:]; pressDepth = [:]
            tags.values.forEach { $0.removeFromSuperview() }
            boxes = [:]
            tags = [:]; litLevels = [:]; outlines = [:]; pressedLast = []; markers = [:]; markerMaterials = [:]; hiddenSide = [:]

            camera.camera = SCNCamera()
            camera.camera?.fieldOfView = Self.homeLens
            camera.camera?.wantsHDR = false
            scene.rootNode.addChildNode(camera)
            ControllerStage.install(in: scene)

            console = ConsoleControllerModels.build(for: parent.profile.system, saturn3DPad: parent.saturn3DPad, wii: parent.wii)
            // Console sticks are tappable targets too; a stick that is also a button (L3) is already a part.
            for (side, stick) in console.sticks where console.parts[.console(side == .left ? .l3 : .r3)] == nil {
                console.parts[.console(side == .left ? .l3 : .r3)] = stick
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.parent.state.pick != nil else { return }
                self.parent.state.pick = nil
                self.parent.selection = nil
            }
            modern = ModernControllerModels.build(for: parent.state.kind)
            // The d-pad's arms are buttons like any other: key them by their direction.
            for (direction, source) in [(DpadDirection.up, GuideSource.dpadUp), (.down, .dpadDown), (.left, .dpadLeft), (.right, .dpadRight)] {
                if let arm = modern.parts.removeValue(forKey: .dpad(direction)) { modern.parts[.modern(source)] = arm }
            }
            // So is Menu (its tap; holding it always opens Texel's menu).
            if let menu = modern.parts.removeValue(forKey: .menu) { modern.parts[.modern(.menu)] = menu }
            if needsLabelSwap { swapNintendoFaceButtons() }

            consoleHolder = holder(for: console)
            modernHolder = holder(for: modern)
            scene.rootNode.addChildNode(consoleHolder)
            scene.rootNode.addChildNode(modernHolder)
            prepare(console)
            prepare(modern)
            addMarkers(console)
            addMarkers(modern)

            consoleTitle.text = parent.profile.system.name.uppercased()
            // An unrecognised controller is called by the name it reports.
            let reported = parent.state.capabilities.name
            modernTitle.text = (parent.state.kind == .generic && !reported.isEmpty ? reported : parent.state.kind.title.localized).uppercased()

            // Buttons the connected controller doesn't have get no name tag.
            for source in GuideSource.allCases where modern.parts[.modern(source)] != nil && !parent.state.capabilities.missing.contains(source) {
                let tag = TagLabel(style: .plain)
                tag.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tagTapped(_:))))
                tag.tag = GuideSource.allCases.firstIndex(of: source) ?? 0
                overlay.insertSubview(tag, belowSubview: consoleTag)
                tags[source] = tag
            }
            consoleTag.isHidden = true
            consoleTagAnchor = nil

            link = SCNNode()
            scene.rootNode.addChildNode(link)
            view?.scene = scene
            view?.pointOfView = camera
            snapshot = nil
            buildPlan()
        }

        /// The points the overlay needs, in each node's own space, so the render thread only has to project them.
        private func buildPlan() {
            func top(_ node: SCNNode) -> SCNVector3 {
                let (low, high) = box(node)
                guard low.x <= high.x else { return SCNVector3Zero }
                return SCNVector3((low.x + high.x) / 2, high.y, (low.z + high.z) / 2)
            }
            func middle(_ node: SCNNode) -> SCNVector3 {
                let (low, high) = box(node)
                guard low.x <= high.x else { return SCNVector3Zero }
                return SCNVector3((low.x + high.x) / 2, (low.y + high.y) / 2, (low.z + high.z) / 2)
            }
            func corners(_ node: SCNNode) -> [SCNVector3] {
                let (low, high) = box(node)
                return [low.x, high.x].flatMap { x in [low.y, high.y].flatMap { y in [low.z, high.z].map { z in SCNVector3(x, y, z) } } }
            }
            var anchors: [GuideSource: ProjectionPlan.Anchor] = [:]
            for source in GuideSource.allCases {
                guard let node = modern.parts[.modern(source)] else { continue }
                let marker = markers[.modern(source)]
                anchors[source] = .init(node: node, local: top(node), marker: marker, markerLocal: marker.map(middle) ?? SCNVector3Zero)
            }
            let tag = consoleTagAnchor.map { (node: $0, local: middle($0)) }
            let made = ProjectionPlan(console: (console.root, corners(console.root)), modern: (modern.root, corners(modern.root)),
                                      anchors: anchors, consoleTag: tag)
            planLock.lock()
            plan = made
            planLock.unlock()
            overlayDirty = true
        }

        /// Render thread: measures where everything the overlay needs lands on screen, then hands it to the main thread.
        /// Asking the view to project points from the main thread waits on the render thread's lock every time; here the
        /// lock is already held, so it's cheap.
        nonisolated func renderer(_ renderer: any SCNSceneRenderer, didApplyAnimationsAtTime time: TimeInterval) {
            planLock.lock()
            let plan = self.plan
            planLock.unlock()
            guard let plan, let pov = renderer.pointOfView else { return }
            func project(_ node: SCNNode, _ point: SCNVector3) -> CGPoint? {
                let projected = renderer.projectPoint(node.presentation.convertPosition(point, to: nil))
                guard projected.z > 0, projected.z < 1 else { return nil }
                return CGPoint(x: CGFloat(projected.x), y: CGFloat(projected.y))
            }
            func rect(_ root: (node: SCNNode, corners: [SCNVector3])) -> CGRect? {
                var rect = CGRect.null
                for corner in root.corners { if let point = project(root.node, corner) { rect = rect.union(CGRect(origin: point, size: .zero)) } }
                return rect.isNull ? nil : rect
            }
            var anchors: [GuideSource: CGPoint] = [:]
            for (source, anchor) in plan.anchors {
                if let marker = anchor.marker, !marker.isHidden {
                    anchors[source] = project(marker, anchor.markerLocal)
                } else {
                    anchors[source] = project(anchor.node, anchor.local)
                }
            }
            let snap = ProjectionSnapshot(consoleRect: rect(plan.console), modernRect: rect(plan.modern), anchors: anchors,
                                          consoleTag: plan.consoleTag.flatMap { project($0.node, $0.local) },
                                          eye: pov.presentation.simdWorldTransform,
                                          lens: pov.presentation.camera?.fieldOfView ?? 40)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.snapshot != snap else { return }
                self.snapshot = snap
                self.overlayDirty = true
            }
        }

        /// GameController reports some Nintendo controllers by label (buttonA is the right-hand A) rather than by
        /// position. Then the parts keyed by position are swapped so the right physical button lights.
        private var needsLabelSwap: Bool {
            guard parent.state.kind.isNintendoLayout, let pad = controller?.extendedGamepad else { return false }
            return pad.buttonA.sfSymbolsName?.hasPrefix("a") == true
        }

        private func swapNintendoFaceButtons() {
            let swaps: [(GuideSource, GuideSource)] = [(.south, .east), (.west, .north)]
            for (one, other) in swaps {
                let first = modern.parts[.modern(one)]
                modern.parts[.modern(one)] = modern.parts[.modern(other)]
                modern.parts[.modern(other)] = first
            }
        }

        /// Wraps a model in a node the layout scales and moves.
        private func holder(for model: ControllerModel) -> SCNNode {
            let holder = SCNNode()
            holder.addChildNode(model.root)
            let (low, high) = model.root.boundingBox
            // Centre the model on its own footprint.
            model.root.position = SCNVector3(-(low.x + high.x) / 2, -low.y, -(low.z + high.z) / 2)
            return holder
        }

        private func footprint(_ model: ControllerModel) -> (width: Float, depth: Float, height: Float) {
            let (low, high) = model.root.boundingBox
            return (max(0.01, high.x - low.x), max(0.01, high.z - low.z), max(0.01, high.y - low.y))
        }

        /// Gives every part its own materials (so lighting one never lights another) and remembers how it rests.
        private func prepare(_ model: ControllerModel) {
            let size = footprint(model)
            for (part, node) in model.parts {
                var materials: [(SCNMaterial, Any?)] = []
                node.enumerateHierarchy { child, _ in
                    guard let geometry = child.geometry else { return }
                    let copy = geometry.copy() as! SCNGeometry
                    copy.materials = geometry.materials.map { $0.copy() as! SCNMaterial }
                    child.geometry = copy
                    for material in copy.materials {
                        // A rim glow for "can choose" and "now": the edges light up and the part keeps its own look.
                        material.shaderModifiers = [.fragment: Self.rimShader]
                        material.setValue(Float(0), forKey: "texelRim")
                        material.setValue(SCNVector3(0, 0, 0), forKey: "texelRimColor")
                        materials.append((material, material.emission.contents))
                    }
                }
                partMaterials[part] = materials
                outlines[part] = makeOutline(for: node, modelWidth: size.width)
                partOfNode[ObjectIdentifier(node)] = part
                restPosition[part] = node.position
                pressDepth[part] = size.height * 0.07
            }
            for node in model.sticks.values { restOrientation[ObjectIdentifier(node)] = node.simdOrientation }
        }

        /// A ring and an arrow over each hidden part: on the surface above a part underneath, or just behind a part on
        /// the back. Markers belong to their part, so tapping one works like tapping the part.
        private func addMarkers(_ model: ControllerModel) {
            let (low, high) = model.root.boundingBox
            let size = max(high.x - low.x, high.z - low.z)
            for (part, side) in model.hidden {
                guard let node = model.parts[part] else { continue }
                hiddenSide[part] = side
                let (partLow, partHigh) = node.boundingBox
                let centre = node.convertPosition(SCNVector3((partLow.x + partHigh.x) / 2, (partLow.y + partHigh.y) / 2,
                                                             (partLow.z + partHigh.z) / 2), to: model.root)
                let marker = SCNNode()
                let radius = CGFloat(size * 0.04)
                // Two-tone, like a map pin: a dark ring and arrow with a bright edge, so the marker shows on white, black
                // and coloured controllers alike.
                let ring = SCNNode(), arrow = SCNNode()
                var materials: [(SCNMaterial, UIColor)] = []
                func piece(_ geometry: SCNGeometry, _ color: UIColor, order: Int, in group: SCNNode) {
                    let material = SCNMaterial()
                    material.lightingModel = .constant
                    material.diffuse.contents = color
                    material.readsFromDepthBuffer = false
                    geometry.materials = [material]
                    let node = SCNNode(geometry: geometry)
                    node.renderingOrder = order
                    node.castsShadow = false
                    group.addChildNode(node)
                    materials.append((material, color))
                }
                let edge = UIColor.white.withAlphaComponent(0.95)
                let core = UIColor(red: 0.07, green: 0.08, blue: 0.14, alpha: 0.95)
                piece(SCNTorus(ringRadius: radius, pipeRadius: radius * 0.2), edge, order: 16, in: ring)
                piece(SCNTorus(ringRadius: radius, pipeRadius: radius * 0.12), core, order: 17, in: ring)
                piece(SCNCone(topRadius: 0, bottomRadius: radius * 0.6, height: radius * 1.15), edge, order: 16, in: arrow)
                let tip = SCNCone(topRadius: 0, bottomRadius: radius * 0.42, height: radius * 0.85)
                piece(tip, core, order: 17, in: arrow)
                arrow.childNodes.last?.position = SCNVector3(0, Float(radius) * 0.08, 0)
                marker.addChildNode(ring)
                marker.addChildNode(arrow)
                switch side {
                case .underside:
                    // On the shell right above the part, with the arrow pointing down into it.
                    let hits = model.root.hitTestWithSegment(from: SCNVector3(centre.x, high.y + 1, centre.z),
                                                             to: SCNVector3(centre.x, low.y - 1, centre.z), options: nil)
                    let surface = hits.first.map { model.root.convertPosition($0.worldCoordinates, from: nil).y } ?? high.y
                    marker.position = SCNVector3(centre.x, surface + Float(radius) * 0.4, centre.z)
                    arrow.position = SCNVector3(0, Float(radius) * 1.3, 0)
                    arrow.eulerAngles = SCNVector3(Float.pi, 0, 0)
                case .back:
                    // Just behind the back edge, standing up and facing the viewer, with the arrow pointing at the part.
                    // Measured from the part itself, not the whole model: on a clamshell (DS, 3DS) the model's back is the
                    // raised top screen, while the shoulder buttons are at the hinge.
                    // A part that hangs far below the body over it (the GameCube's triggers, under its shoulders) would
                    // put the marker in front of the face: the model says where to stand it instead.
                    let height = model.markerHeights[part].map { Float($0) } ?? centre.y
                    marker.position = SCNVector3(centre.x, height, centre.z - Float(radius) * 1.6)
                    ring.eulerAngles = SCNVector3(Float.pi / 2, 0, 0)
                    arrow.position = SCNVector3(0, 0, Float(radius) * 1.2)
                    arrow.eulerAngles = SCNVector3(Float.pi / 2, 0, 0)
                }
                // Steady, slightly see-through, so it reads as a hint. (A pulse would make SceneKit redraw every frame.)
                marker.opacity = 0.85
                model.root.addChildNode(marker)
                markers[part] = marker
                markerMaterials[part] = materials
                partOfNode[ObjectIdentifier(marker)] = part
            }
        }

        /// Puts the two controllers side by side when the view is wide and one above the other when it is tall, then
        /// frames them.
        /// The framing `layout(for:)` last used.
        private var laidOutSideways = false

        /// The page switched between its upright and sideways arrangement without the view changing size.
        func framingChanged() {
            if parent.sideways != laidOutSideways, lastSize != .zero { layout(for: lastSize) }
        }

        func layout(for size: CGSize) {
            lastSize = size
            laidOutSideways = parent.sideways
            let tall = size.height > size.width * 1.05
            // Sideways on a phone no columns of names stand beside the controllers, so they sit closer and fill the width.
            let snug = parent.sideways && !tall
            let slotWidth: Float = 4.6, slotDepth: Float = tall ? 2.8 : 3.2
            for (model, holder) in [(console, consoleHolder), (modern, modernHolder)] {
                let print = footprint(model)
                let scale = min(slotWidth / print.width, slotDepth / print.depth)
                holder.scale = SCNVector3(scale, scale, scale)
            }
            let gap: Float = tall ? 2.35 : (snug ? 2.45 : 2.75)
            // In portrait the controllers are stacked by their real depth, with room between them for the lower one's
            // title and shoulder tags.
            let consoleDepth = footprint(console).depth * consoleHolder.scale.z
            let modernDepth = footprint(modern).depth * modernHolder.scale.z
            let between: Float = 2.3
            let stack = consoleDepth + between + modernDepth
            if tall {
                consoleHolder.position = SCNVector3(0, 0, -stack / 2 + consoleDepth / 2)
                modernHolder.position = SCNVector3(0, 0, stack / 2 - modernDepth / 2)
            } else {
                consoleHolder.position = SCNVector3(-gap, 0, 0)
                modernHolder.position = SCNVector3(gap, 0, 0)
            }
            // Look down from in front and above, far enough back that both fit.
            let elevation: Float = tall ? 0.95 : 0.8
            // Room at the sides for the columns of name tags.
            let halfWidth: Float = tall ? slotWidth / 2 + 1.9 : gap + slotWidth / 2 + (snug ? 0.6 : 1.7)
            // Room behind the far controller for its title.
            let halfDepth: Float = tall ? stack / 2 + 1.0 : slotDepth / 2 + 1.1
            // Frame for the width left between the page's side bars (an open iPhone Duo's status strip), kept centred.
            let sideInset = max(parent.chrome.leading, parent.chrome.trailing, view?.safeAreaInsets.left ?? 0,
                                view?.safeAreaInsets.right ?? 0)
            let aspect = Float(max(1, size.width - 2 * sideInset) / size.height)
            let vertical: Float = 40 * .pi / 180
            let horizontal = 2 * atan(tan(vertical / 2) * aspect)
            // Tall models (an open DS or 3DS lid) rise towards the top of the view, so their height counts too.
            let tallest = max(footprint(console).height * consoleHolder.scale.y, footprint(modern).height * modernHolder.scale.y)
            let projectedDepth = halfDepth * sin(elevation) + tallest * cos(elevation) * 0.6 + 0.4
            let distance = max(halfWidth / tan(horizontal / 2), projectedDepth / tan(vertical / 2)) * (snug ? 1.03 : 1.08)
            camera.camera?.projectionDirection = .vertical
            // Sideways on a phone the title bar takes the top of a short screen: the camera looks a little above the
            // controllers, which sets them (and their names under them) lower, in the middle of what is left.
            let target = SCNVector3(0, snug ? 0.9 : 0, 0)
            camera.position = SCNVector3(0, target.y + distance * sin(elevation), distance * cos(elevation))
            #if DEBUG
            // `-guideCamera underside` or `-guideCamera back` looks from below or from behind, for checking models.
            switch TestHooks.camera {
            case "underside": camera.position = SCNVector3(0, -distance * 0.55, distance * 0.84)
            case "back": camera.position = SCNVector3(0, distance * 0.45, -distance * 0.9)
            default: break
            }
            #endif
            camera.look(at: target)
            view?.pointOfView = camera
            view?.defaultCameraController.target = target
            homeTarget = target
            homeElevation = elevation
            homeDistance = distance
            updateLink()
            if appliedFocus != .both { let focus = appliedFocus; appliedFocus = .both; applyFocus(focus) }
        }

        /// Glides the camera to frame both controllers or one of them, and turns around whatever it frames.
        func applyFocus(_ focus: GuideFocus) {
            guard focus != appliedFocus, lastSize != .zero else { return }
            appliedFocus = focus
            var centre = homeTarget
            var distance = homeDistance
            if focus != .both {
                let (model, holder) = focus == .console ? (console, consoleHolder) : (modern, modernHolder)
                let print = footprint(model)
                let width = print.width * holder.scale.x, depth = print.depth * holder.scale.z
                let height = print.height * holder.scale.y
                centre = SCNVector3(holder.position.x, height / 2, holder.position.z)
                let aspect = Float(lastSize.width / lastSize.height)
                let vertical: Float = 40 * .pi / 180
                let horizontal = 2 * atan(tan(vertical / 2) * aspect)
                // Leave room at the sides for the tag columns.
                distance = max((width / 2 + 1.3) / tan(horizontal / 2), (depth / 2 * sin(homeElevation) + height + 0.4) / tan(vertical / 2))
            }
            var position = SCNVector3(centre.x, centre.y + distance * sin(homeElevation), centre.z + distance * cos(homeElevation))
            #if DEBUG
            // `-guideCamera underside|back|top` with `-guideFocus`: one model from below, from behind or from straight above.
            switch TestHooks.camera {
            case "underside": position = SCNVector3(centre.x, centre.y - distance * 0.55, centre.z + distance * 0.84)
            case "back": position = SCNVector3(centre.x, centre.y + distance * 0.45, centre.z - distance * 0.9)
            case "top": position = SCNVector3(centre.x, centre.y + distance, centre.z + distance * 0.02)
            default: break
            }
            #endif
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0.5
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            view?.pointOfView = camera
            camera.position = position
            camera.look(at: centre)
            camera.camera?.fieldOfView = Self.homeLens
            SCNTransaction.commit()
            view?.defaultCameraController.target = centre
        }

        /// The middle of a node's own geometry in scene space. A part's origin can be anywhere (some models build parts
        /// in the controller's own coordinates), so the arc aims at the geometry, not the origin.
        static func centre(of node: SCNNode) -> SCNVector3 {
            let (low, high) = node.boundingBox
            guard low.x <= high.x else { return node.convertPosition(SCNVector3Zero, to: nil) }
            return node.convertPosition(SCNVector3((low.x + high.x) / 2, (low.y + high.y) / 2, (low.z + high.z) / 2), to: nil)
        }

        /// The console button's printed name, or the d-pad direction.
        static func consoleName(_ button: RetroPad, _ system: GameSystem, wii: WiiController = .nunchuk) -> String {
            switch button {
            case .up: "D-pad up".localized
            case .down: "D-pad down".localized
            case .left: "D-pad left".localized
            case .right: "D-pad right".localized
            default: system.padButtonName(button, wii: wii).localized
            }
        }

        // MARK: Labels

        // MARK: Overlay layout

        /// The middle of a node's geometry in scene space, from its cached box.
        private func centre(_ node: SCNNode) -> SCNVector3 {
            let (low, high) = box(node)
            guard low.x <= high.x else { return node.convertPosition(SCNVector3Zero, to: nil) }
            return node.convertPosition(SCNVector3((low.x + high.x) / 2, (low.y + high.y) / 2, (low.z + high.z) / 2), to: nil)
        }

        /// A node's bounding box, measured once.
        private func box(_ node: SCNNode) -> (SCNVector3, SCNVector3) {
            let key = ObjectIdentifier(node)
            if let known = boxes[key] { return known }
            let measured = node.boundingBox
            boxes[key] = measured
            return measured
        }

        /// The screen rectangle a controller covers, from the render thread's latest measurement.
        private func screenRect(of model: ControllerModel) -> CGRect? {
            model.root === console.root ? snapshot?.consoleRect : snapshot?.modernRect
        }

        /// The point a tag points at: the top of a part, or its marker when the part is hidden from view.
        private func anchor(of part: ControllerPart) -> CGPoint? {
            guard case .modern(let source) = part else { return nil }
            return snapshot?.anchors[source] ?? nil
        }

        /// Puts every name and tag on screen. Each one goes in the best free spot near where it belongs; one with no
        /// clean spot is left out rather than piled on top of another.
        /// The bottom controls' frame the overlay was last laid out for.
        private var laidOutBottomBar: CGRect?

        /// How much of each edge the page covers: its bars, the bottom controls and the status area.
        private func covered(in view: UIView) -> UIEdgeInsets {
            let chrome = parent.chrome, safe = view.safeAreaInsets
            var bottom = max(chrome.bottom, safe.bottom)
            if let bar = parent.state.bottomBarFrame, bar.height > 0 {
                let top = view.convert(bar, from: nil).minY
                bottom = max(bottom, view.bounds.maxY - top)
            }
            return UIEdgeInsets(top: max(chrome.top, safe.top), left: max(chrome.leading, safe.left),
                                bottom: bottom, right: max(chrome.trailing, safe.right))
        }

        private func layoutOverlay() {
            guard let view, view.bounds.width > 1 else { return }
            // Labels stay in the part of the screen the page leaves free: never under the title bar, the pickers, the
            // bottom panel or the status area (the right edge of an open iPhone Duo).
            laidOutBottomBar = parent.state.bottomBarFrame
            let free = view.bounds.inset(by: covered(in: view)).insetBy(dx: 6, dy: 6)
            var taken: [CGRect] = []
            let path = UIBezierPath()
            defer { leaders.path = path.cgPath }

            /// The first spot near `point` that is inside the free area and clear of everything placed so far.
            func spot(for size: CGSize, near point: CGPoint, offsets: [CGPoint]) -> CGRect? {
                for offset in offsets {
                    let frame = CGRect(x: point.x + offset.x - size.width / 2, y: point.y + offset.y - size.height / 2,
                                       width: size.width, height: size.height)
                    if free.contains(frame), !taken.contains(where: { $0.insetBy(dx: -2, dy: -2).intersects(frame) }) { return frame }
                }
                return nil
            }
            let step: CGFloat = 22
            let around: [CGPoint] = [CGPoint(x: 0, y: -16), CGPoint(x: 0, y: 16), CGPoint(x: -44, y: 0), CGPoint(x: 44, y: 0),
                                     CGPoint(x: 0, y: -16 - step), CGPoint(x: 0, y: 16 + step)]

            // 1. The console button being pressed or chosen: the most important label, placed first.
            if !consoleTag.isHidden {
                let lifted = (snapshot?.lens ?? 40) < 30
                    ? [CGPoint(x: 0, y: -80), CGPoint(x: 60, y: -70), CGPoint(x: -60, y: -70), CGPoint(x: 0, y: 80)] : around
                if let point = snapshot?.consoleTag, free.contains(point),
                   let frame = spot(for: consoleTag.intrinsicContentSize, near: point, offsets: lifted) {
                    if lifted != around {
                        path.move(to: CGPoint(x: frame.midX, y: frame.midY))
                        path.addLine(to: point)
                    }
                    consoleTag.frame = frame
                    consoleTag.alpha = 1
                    taken.append(frame)
                } else {
                    consoleTag.alpha = 0
                }
            }

            // 2. The player's controller's tags: in columns beside it when it fits on screen with room to spare, otherwise
            // (zoomed in) right next to each button that is on screen. A tag with no clean spot is left out.
            let consoleRect = screenRect(of: console), modernRect = screenRect(of: modern)
            var visible: [(GuideSource, TagLabel, CGPoint)] = []
            for (source, tag) in tags where !tag.isHidden {
                if let point = anchor(of: .modern(source)), free.contains(point) {
                    visible.append((source, tag, point))
                } else {
                    tag.alpha = 0
                }
            }
            // Zoomed in close, the view is for looking at the model: only the chosen button keeps its name, set off the
            // controller on a leader line so it never sits on a button. The rest come back on zooming out.
            // Two calm states only: the overview (whole controller in view with room for the columns) shows every name;
            // anything else (zoomed, slid or turned) shows just the chosen button's name.
            // Sideways on a phone, with both controllers in view, there is no room for the columns: only the chosen
            // button is named, and the controllers keep their titles. Framing the player's controller brings them back.
            let overview = (snapshot?.lens ?? 40) >= 30
            let sparse = parent.sideways && appliedFocus == .both && overview
            let columns = modernRect.flatMap { rect in
                !overview || sparse ? nil
                    : columnFrames(for: visible, beside: rect, avoiding: [consoleRect].compactMap { $0 }, in: free)
            }
            let closeUp = columns == nil
            if closeUp {
                let centre = modernRect.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: free.midX, y: free.midY)
                for (_, tag, point) in visible {
                    guard tag.style == .accent else { tag.alpha = 0; continue }
                    var direction = CGPoint(x: point.x - centre.x, y: point.y - centre.y)
                    let length = max(hypot(direction.x, direction.y), 0.001)
                    direction = length < 1 ? CGPoint(x: 0, y: -1) : CGPoint(x: direction.x / length, y: direction.y / length)
                    let reach: [CGFloat] = [70, 100, 130]
                    let side = CGPoint(x: -direction.y, y: direction.x)
                    let offsets = reach.flatMap { r in [CGPoint(x: direction.x * r, y: direction.y * r),
                                                        CGPoint(x: direction.x * r + side.x * 40, y: direction.y * r + side.y * 40),
                                                        CGPoint(x: direction.x * r - side.x * 40, y: direction.y * r - side.y * 40)] }
                    if let frame = spot(for: tag.intrinsicContentSize, near: point, offsets: offsets) {
                        tag.frame = frame
                        tag.alpha = 1
                        taken.append(frame)
                        path.move(to: CGPoint(x: frame.midX, y: frame.midY))
                        path.addLine(to: point)
                        path.append(UIBezierPath(arcCenter: point, radius: 2.5, startAngle: 0, endAngle: .pi * 2, clockwise: true))
                    } else {
                        tag.alpha = 0
                    }
                }
            } else if let frames = columns {
                for (index, item) in visible.enumerated() {
                    let (_, tag, point) = item
                    let frame = frames[index]
                    tag.frame = frame
                    tag.alpha = 1
                    taken.append(frame)
                    path.move(to: CGPoint(x: frame.midX < point.x ? frame.maxX : frame.minX, y: frame.midY))
                    path.addLine(to: point)
                    path.append(UIBezierPath(arcCenter: point, radius: 2, startAngle: 0, endAngle: .pi * 2, clockwise: true))
                }
            }

            // 3. Controller names, only while the whole controller is in view, beside it where nothing else is.
            let controllers = [consoleRect, modernRect].compactMap { $0 }
            for (label, rect) in [(consoleTitle, consoleRect), (modernTitle, modernRect)] {
                // Framed snugly, a controller's outline (the box round all of it) may reach a little past the free area
                // while the controller itself is whole.
                let whole = sparse ? free.insetBy(dx: -32, dy: -18) : free
                guard !closeUp || sparse, let rect, whole.contains(rect.insetBy(dx: 2, dy: 2)) else { label.isHidden = true; continue }
                let size = label.intrinsicContentSize
                let gap: CGFloat = 8
                let spots = [
                    CGRect(x: rect.midX - size.width / 2, y: rect.maxY + gap, width: size.width, height: size.height),
                    CGRect(x: rect.midX - size.width / 2, y: rect.minY - gap - size.height, width: size.width, height: size.height),
                    CGRect(x: rect.maxX + gap, y: rect.midY - size.height / 2, width: size.width, height: size.height),
                    CGRect(x: rect.minX - gap - size.width, y: rect.midY - size.height / 2, width: size.width, height: size.height),
                ]
                if let frame = spots.first(where: { frame in
                    free.contains(frame) && !(controllers + taken).contains(where: { $0.intersects(frame) })
                }) {
                    label.frame = frame
                    label.isHidden = false
                    taken.append(frame)
                } else {
                    label.isHidden = true
                }
            }

            updateFade()
        }

        /// Frames for tags in a column on each side of the controller, each at its button's height and spaced so none
        /// overlap, or nil when the columns don't fit (zoomed in, or the controller fills the width).
        private func columnFrames(for items: [(GuideSource, TagLabel, CGPoint)], beside rect: CGRect, avoiding obstacles: [CGRect],
                                  in free: CGRect) -> [CGRect]? {
            guard rect.width < free.width * 0.8, free.contains(rect.insetBy(dx: 4, dy: 4)) else { return nil }
            var leftIndexes: [Int] = [], rightIndexes: [Int] = []
            for (index, item) in items.enumerated() {
                if item.2.x < rect.midX { leftIndexes.append(index) } else { rightIndexes.append(index) }
            }
            func widest(_ indexes: [Int]) -> CGFloat { indexes.map { items[$0].1.intrinsicContentSize.width }.max() ?? 0 }
            // A column that would run into the other controller (side by side in landscape) joins the other side.
            // The columns stand clear of the controller, out to halfway into the free space beside it.
            let room = min(rect.minX - free.minX, free.maxX - rect.maxX)
            let gap = min(max(22, (room - max(widest(leftIndexes), 40)) * 0.45), 60)
            let leftColumn = CGRect(x: rect.minX - gap - widest(leftIndexes), y: rect.minY, width: widest(leftIndexes), height: rect.height)
            if obstacles.contains(where: { $0.intersects(leftColumn) }) {
                rightIndexes += leftIndexes
                leftIndexes = []
            }
            var frames = [CGRect](repeating: .zero, count: items.count)
            for (indexes, isLeft) in [(leftIndexes, true), (rightIndexes, false)] {
                let sorted = indexes.sorted { items[$0].2.y < items[$1].2.y }
                var bottom = -CGFloat.infinity
                var column: [(Int, CGRect)] = []
                for index in sorted {
                    let size = items[index].1.intrinsicContentSize
                    // A wide tag tucks in at the screen edge rather than switching the columns off.
                    let x = min(max(isLeft ? rect.minX - gap - size.width : rect.maxX + gap, free.minX), free.maxX - size.width)
                    let y = max(items[index].2.y - size.height / 2, bottom + 4)
                    let frame = CGRect(x: x, y: y, width: size.width, height: size.height)
                    column.append((index, frame))
                    bottom = frame.maxY
                }
                if let last = column.last?.1, last.maxY > free.maxY {
                    let shift = last.maxY - free.maxY
                    column = column.map { ($0.0, $0.1.offsetBy(dx: 0, dy: -shift)) }
                }
                for (index, frame) in column {
                    guard free.contains(frame) else { return nil }
                    frames[index] = frame
                }
            }
            return frames
        }

        /// Tags and leader lines fade out while the view turns (they'd trail a frame behind) and come back once it
        /// settles.
        private func updateFade() {
            guard let eye = snapshot?.eye else { return }
            let now = CACurrentMediaTime()
            if eye != lastEye {
                lastEye = eye
                lastMove = now
            }
            let target: Float = now - lastMove < 0.18 ? 0 : 1
            guard overlay.layer.opacity != target else { return }
            CATransaction.begin()
            CATransaction.setAnimationDuration(target == 0 ? 0.12 : 0.25)
            overlay.layer.opacity = target
            CATransaction.commit()
        }

        @objc private func tagTapped(_ gesture: UITapGestureRecognizer) {
            guard let index = gesture.view?.tag, GuideSource.allCases.indices.contains(index) else { return }
            handle(.modern(GuideSource.allCases[index]))
        }

        // MARK: State

        /// The console button a modern part presses, if any.
        private func consolePart(for part: ControllerPart) -> ControllerPart? {
            let system = parent.profile.system
            switch part {
            case .modern(let source):
                // A button that is a shortcut on its own presses nothing on the console.
                if let button = HotkeyButton(source), parent.profile.hotkeyAction(pressing: button) != nil { return nil }
                guard let target = parent.profile.guideTarget(for: source, wii: parent.wii),
                      system.assignableButtons(wii: parent.wii).contains(where: { $0.button == target }) else {
                    return nil
                }
                return .console(target)
            case .dpad(let direction): return .console(Self.arm(direction))
            case .menu: return .console(system.guideMenuTarget(wii: parent.wii))
            case .console: return nil
            }
        }

        /// Updates captions and highlights from the profile, the selection and what is held.
        func refresh() {
            overlayDirty = true
            let profile = parent.profile
            for (source, label) in tags {
                let text = profile.guideTagText(for: source, menuTrigger: parent.menuTrigger, wii: parent.wii)
                let target = profile.guideTarget(for: source, wii: parent.wii)
                let chosen = source == parent.selection
                // Buttons that do nothing on this console carry no tag, unless chosen, so the useful ones stand out.
                label.isHidden = text == nil && !chosen
                // The d-pad keeps quiet while it does its usual job.
                if source.isDpad, target == profile.guideStandardTarget(for: source, wii: parent.wii), !chosen { label.isHidden = true }
                label.text = text ?? "Nothing".localized
                if let target, consolePart(for: .modern(source)) != nil, parent.turbo & target.bit != 0, !label.isHidden {
                    label.text = (label.text ?? "") + " · " + "Turbo".localized
                }
                label.style = chosen ? .accent : .plain
            }
            applyLighting()
        }

        private func applyLighting() {
            var levels: [ControllerPart: CGFloat] = [:]
            for part in pickCandidates() { levels[part] = 0.28 }
            var chosen: Set<ControllerPart> = []
            if let selection = parent.selection { chosen.insert(.modern(selection)) }
            switch parent.state.pick {
            case .stick(let side)?: chosen.insert(.modern(side == .left ? .l3 : .r3))
            case .console(let button)?: chosen.insert(.console(button))
            case .consoleStick(let target)?: chosen.formUnion(stickParts(target))
            default: break
            }
            for part in chosen {
                levels[part] = 0.6
                if parent.state.pick == nil || parent.selection != nil, let target = consolePart(for: part) { levels[target] = 0.6 }
            }
            // What the pending choice is set to now: amber, so it stands apart from what could be chosen.
            var current: Set<ControllerPart> = []
            switch parent.state.pick {
            case .button(let source)?:
                if let target = consolePart(for: .modern(source)) { current.insert(target) }
            case .stick(let side)?:
                if let moves = parent.profile.guideStick(movedBy: side) { current.formUnion(stickParts(moves)) }
            case .console(let button)?:
                for source in parent.profile.guideSources(for: button) where consolePart(for: .modern(source)) != nil {
                    current.insert(.modern(source))
                }
            case .consoleStick(let stick)?:
                if let side = parent.profile.guideSide(moving: stick) { current.insert(.modern(side == .left ? .l3 : .r3)) }
            case nil:
                break
            }
            for part in current where node(for: part) != nil { levels[part] = 0.9 }
            currentParts = current
            for part in pressedLast {
                levels[part] = 0.95
                if let target = consolePart(for: part) { levels[target] = 0.95 }
            }
            for part in Set(litLevels.keys).union(levels.keys) { setLit(part, levels[part] ?? 0) }
            litLevels = levels
            updateLink()
        }

        private func node(for part: ControllerPart) -> SCNNode? {
            switch part {
            case .console: console.parts[part]
            default: modern.parts[part]
            }
        }

        private func setLit(_ part: ControllerPart, _ level: CGFloat) {
            guard let node = node(for: part) else { return }
            let on = level > 0
            let held = level >= 0.95
            let glow = currentParts.contains(part) && level < 0.95 ? Self.currentColor : accent
            // Every highlight is a rim glow that keeps the part's own colour and markings; stronger for the chosen part and
            // what is held. A held part also gets a faint tint so a press reads at a glance.
            let strength: Float = level >= 0.95 ? 1.7 : level >= 0.6 ? 1.35 : 1
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
            glow.getRed(&red, green: &green, blue: &blue, alpha: nil)
            if let outline = outlines[part] {
                outline.colour.diffuse.contents = glow
                for hull in outline.nodes where hull.isHidden == on { hull.isHidden = !on }
            }
            for (material, rest) in partMaterials[part] ?? [] {
                material.emission.contents = held ? glow.withAlphaComponent(0.22) : rest
                material.setValue(Float(on ? strength * 0.5 : 0), forKey: "texelRim")
                material.setValue(SCNVector3(Float(red), Float(green), Float(blue)), forKey: "texelRimColor")
            }
            // Lit, the dark core turns the accent colour and the bright edge stays.
            for (material, rest) in markerMaterials[part] ?? [] {
                let isEdge = rest.cgColor.components?.first ?? 0 > 0.5
                material.diffuse.contents = on && !isEdge ? accent : rest
            }
            if let rest = restPosition[part] {
                let depth = on && held ? (pressDepth[part] ?? 0) : 0
                SCNTransaction.begin()
                SCNTransaction.animationDuration = 0.06
                node.position = SCNVector3(rest.x, rest.y - depth, rest.z)
                SCNTransaction.commit()
            }
        }

        /// A dotted arc from the pressed (or chosen) button to the console button it presses, and that button's name.
        private func updateLink() {
            link.childNodes.forEach { $0.removeFromParentNode() }
            if consoleTagAnchor != nil {
                consoleTag.isHidden = true
                consoleTagAnchor = nil
                buildPlan()
            }
            let source: ControllerPart? = pressedLast.first { if case .modern = $0 { true } else if case .dpad = $0 { true } else { $0 == .menu } }
            var from: SCNNode?, targetPart: ControllerPart?
            /// A stick's arc is labelled with the stick's name rather than one button's.
            var stickName: String?
            let system = parent.profile.system
            if let source {
                from = markers[source] ?? node(for: source); targetPart = consolePart(for: source)
            } else if case .stick(let side)? = parent.state.pick {
                // Your stick: what it moves now.
                if let moves = parent.profile.guideStick(movedBy: side) {
                    from = modern.sticks[side]; targetPart = stickParts(moves).first
                    stickName = (moves == .main ? system.mainStickName(wii: parent.wii) : system.secondStickName).localized
                }
            } else if case .consoleStick(let stick)? = parent.state.pick {
                // A console stick: which of your sticks moves it now.
                if let side = parent.profile.guideSide(moving: stick) {
                    from = modern.sticks[side]; targetPart = stickParts(stick).first
                    stickName = (stick == .main ? system.mainStickName(wii: parent.wii) : system.secondStickName).localized
                }
            } else if case .console(let button)? = parent.state.pick {
                // A console button: which of your buttons presses it now.
                let presser = GuideSource.allCases.first { modern.parts[.modern($0)] != nil && consolePart(for: .modern($0)) == .console(button) }
                from = presser.flatMap { markers[.modern($0)] ?? node(for: .modern($0)) }; targetPart = .console(button)
            } else if let stickPress {
                from = modern.sticks[stickPress.side]; targetPart = stickPress.part
            } else if let selection = parent.selection {
                from = markers[.modern(selection)] ?? node(for: .modern(selection)); targetPart = consolePart(for: .modern(selection))
            } else {
                from = nil; targetPart = nil
            }
            guard let from, let targetPart, let to = markers[targetPart] ?? node(for: targetPart) else { return }
            // The model tree, not the presentation tree: right after a layout change the presentation is a frame behind.
            let start = Self.centre(of: from), end = Self.centre(of: to)
            let a = SIMD3<Float>(start.x, start.y, start.z), b = SIMD3<Float>(end.x, end.y, end.z)
            let lift = max(Float(1.2), simd_distance(a, b) * 0.35)
            let control = SIMD3<Float>((a.x + b.x) / 2, max(a.y, b.y) + lift, (a.z + b.z) / 2)
            let dot = SCNSphere(radius: 0.045)
            dot.firstMaterial?.lightingModel = .constant
            // While choosing, the arc shows what is assigned now, so it takes the amber of the current assignment.
            let choosing = parent.state.pick != nil
            dot.firstMaterial?.diffuse.contents = choosing ? Self.currentColor : accent
            dot.firstMaterial?.readsFromDepthBuffer = false
            let steps = 26
            for step in 1..<steps {
                let t = Float(step) / Float(steps)
                let point = (1 - t) * (1 - t) * a + 2 * (1 - t) * t * control + t * t * b
                let node = SCNNode(geometry: dot)
                node.position = SCNVector3(point)
                node.renderingOrder = 18
                node.castsShadow = false
                node.opacity = CGFloat(0.35 + 0.65 * sin(Double(t) * .pi))
                link.addChildNode(node)
            }
            if case .console(let button) = targetPart {
                var name = stickName ?? Self.consoleName(button, parent.profile.system, wii: parent.wii)
                switch hiddenSide[targetPart] {
                case .underside: name = String(format: "%@ · underneath".localized, name)
                case .back: name = String(format: "%@ · on the back".localized, name)
                case nil: break
                }
                consoleTag.text = name
                consoleTag.isHidden = false
                consoleTag.style = choosing ? .current : .accent
                consoleTagAnchor = to
                buildPlan()
            }
        }

        // MARK: Live input

        /// Hides a marker once the viewer has turned the controller far enough to see the real part.
        private func updateMarkerVisibility() {
            guard let transform = snapshot?.eye else { return }
            let eye = SCNVector3(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z)
            for (part, marker) in markers {
                let holder = part.isConsole ? consoleHolder : modernHolder
                let seen: Bool = switch hiddenSide[part] {
                case .underside: eye.y < 0
                case .back: eye.z < holder.position.z - 0.5
                case nil: false
                }
                if marker.isHidden != seen { marker.isHidden = seen }
            }
        }

        #if DEBUG
        private var renderedFrames = 0
        private var fpsSince = CACurrentMediaTime()
        private var spinAngle: Float = 0

        /// Debug: counts frames SceneKit actually draws and logs the rate every two seconds (`-guideStats`).
        nonisolated func renderer(_ renderer: any SCNSceneRenderer, didRenderScene scene: SCNScene, atTime time: TimeInterval) {
            guard TestHooks.stats else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.renderedFrames += 1
                let now = CACurrentMediaTime()
                if now - self.fpsSince >= 2 {
                    print(String(format: "texel-guide fps=%.1f", Double(self.renderedFrames) / (now - self.fpsSince)))
                    self.renderedFrames = 0
                    self.fpsSince = now
                }
            }
        }
        #endif

        #if DEBUG
        private var tickTime: CFTimeInterval = 0
        private var tickCount = 0
        #endif

        @objc private func tick() {
            #if DEBUG
            let tickStart = CACurrentMediaTime()
            defer {
                if TestHooks.stats {
                    tickTime += CACurrentMediaTime() - tickStart
                    tickCount += 1
                    if tickCount == 240 {
                        print(String(format: "texel-guide tick avg=%.2fms", tickTime / Double(tickCount) * 1000))
                        tickTime = 0
                        tickCount = 0
                    }
                }
            }
            #endif
            #if DEBUG
            // `-guideSpin` orbits the camera on its own, to measure smoothness without a finger on the screen.
            if TestHooks.spin, let view, view.bounds.width > 1 {
                spinAngle += 0.012
                let radius = simd_length(SIMD2(camera.position.x, camera.position.z))
                camera.position = SCNVector3(radius * sin(spinAngle), camera.position.y, radius * cos(spinAngle))
                camera.look(at: SCNVector3Zero)
            }
            #endif
            updateMarkerVisibility()
            if parent.state.bottomBarFrame != laidOutBottomBar { overlayDirty = true }
            if overlayDirty {
                overlayDirty = false
                layoutOverlay()
            } else {
                updateFade()
            }
            var held: Set<ControllerPart> = []
            var left = SIMD2<Float>.zero, right = SIMD2<Float>.zero
            var pad = controller?.extendedGamepad
            #if DEBUG
            if let hook = TestHooks.held {
                held = hook.parts
                left = hook.left
                right = hook.right
                pad = nil
            }
            #endif
            if let pad {
                for source in GuideSource.allCases where source.isPressed(on: pad) { held.insert(.modern(source)) }
                left = SIMD2(pad.leftThumbstick.xAxis.value, pad.leftThumbstick.yAxis.value)
                right = SIMD2(pad.rightThumbstick.xAxis.value, pad.rightThumbstick.yAxis.value)
            }
            if parent.state.liveSticks.left != left || parent.state.liveSticks.right != right { parent.state.liveSticks = (left, right) }
            tilt(modern.sticks[.left], left)
            tilt(modern.sticks[.right], right)
            let system = parent.profile.system
            let profile = parent.profile
            let consoleLeft = console.sticks[.left]
            // Each console stick leans with the controller stick the profile gives it (after its tuning).
            func tuned(_ side: StickSide) -> SIMD2<Float> {
                let raw = side == .left ? left : right
                let (x, y) = profile.guideStickMapping(side).apply(x: raw.x, y: raw.y)
                return SIMD2(x, y)
            }
            func lean(of stick: GuideStick) -> SIMD2<Float> { profile.guideSide(moving: stick).map(tuned) ?? .zero }
            tilt(consoleLeft, lean(of: .main))
            tilt(console.sticks[.right], lean(of: .second))
            var consoleHeld: Set<ControllerPart> = []
            var stick: (side: StickSide, direction: DpadDirection, part: ControllerPart)?
            for side in [StickSide.left, .right] {
                let mapping = profile.guideStickMapping(side)
                let value = tuned(side)
                switch mapping.target {
                case .buttons:
                    // A stick whose directions press buttons.
                    for direction in Self.directions(value) {
                        guard let button = mapping.button(for: StickDirection(direction)), console.parts[.console(button)] != nil else { continue }
                        consoleHeld.insert(.console(button))
                        stick = stick ?? (side, direction, .console(button))
                    }
                case .dpad:
                    for direction in Self.directions(value) {
                        consoleHeld.insert(.console(Self.arm(direction)))
                        stick = stick ?? (side, direction, .console(Self.arm(direction)))
                    }
                case .standard, .leftStick, .rightStick:
                    let moves = profile.guideStick(movedBy: side)
                    // Consoles without a stick read the left stick as the d-pad.
                    let asDpad = system.hasExtendedPad ? (moves == .main && consoleLeft == nil)
                        : (mapping.target == .leftStick || (mapping.target == .standard && side == .left))
                    if asDpad {
                        for direction in Self.directions(value) {
                            consoleHeld.insert(.console(Self.arm(direction)))
                            stick = stick ?? (side, direction, .console(Self.arm(direction)))
                        }
                    }
                    // The N64's second stick is its C buttons.
                    if system == .n64, moves == .second {
                        for direction in Self.directions(value) {
                            let button: RetroPad = switch direction {
                            case .up: .x
                            case .down: .a
                            case .left: .l
                            case .right: .r
                            }
                            consoleHeld.insert(.console(button))
                            stick = stick ?? (side, direction, .console(button))
                        }
                    }
                case .off:
                    break
                }
            }
            stickPress = stick.map { ($0.side, $0.part) }
            let line = stick.map { stick -> String in
                let side = stick.side == .left ? "Left stick" : "Right stick"
                let way = switch stick.direction {
                case .up: "up"
                case .down: "down"
                case .left: "left"
                case .right: "right"
                }
                guard case .console(let button) = stick.part else { return "" }
                return String(format: "%@ → %@".localized, "\(side) \(way)".localized, Self.consoleName(button, system, wii: parent.wii))
            }
            if parent.state.stickLine != line { parent.state.stickLine = line }
            // Choosing which of your sticks moves a console stick: just move it.
            if case .consoleStick(let target)? = parent.state.pick {
                if simd_length(left) > 0.6 { finish { self.setStick(yours: .left, moves: target) } }
                else if simd_length(right) > 0.6 { finish { self.setStick(yours: .right, moves: target) } }
            }
            let all = held.union(consoleHeld)
            guard all != pressedLast else { return }
            let newlyPressed = held.subtracting(pressedLast)
            pressedLast = all
            // Choosing which of your buttons presses a console button: just press it.
            if case .console(let button)? = parent.state.pick,
               let source = newlyPressed.compactMap({ part -> GuideSource? in if case .modern(let s) = part, s.isAssignable { s } else { nil } }).first {
                finish { self.assign(source, to: button) }
            }
            parent.state.pressed = held.first { if case .modern = $0 { true } else { false } } ?? held.first
            applyLighting()
        }

        private static func arm(_ direction: DpadDirection) -> RetroPad {
            switch direction {
            case .up: .up
            case .down: .down
            case .left: .left
            case .right: .right
            }
        }

        private static func directions(_ stick: SIMD2<Float>) -> [DpadDirection] {
            var result: [DpadDirection] = []
            if stick.y > 0.5 { result.append(.up) }
            if stick.y < -0.5 { result.append(.down) }
            if stick.x < -0.5 { result.append(.left) }
            if stick.x > 0.5 { result.append(.right) }
            return result
        }

        private func tilt(_ node: SCNNode?, _ value: SIMD2<Float>) {
            guard let node, let rest = restOrientation[ObjectIdentifier(node)] else { return }
            let reach: Float = 0.38
            let forward = simd_quatf(angle: -value.y * reach, axis: SIMD3(1, 0, 0))
            let side = simd_quatf(angle: -value.x * reach, axis: SIMD3(0, 0, 1))
            let turned = rest * forward * side
            // Only touch the node when the stick moved: any change makes SceneKit draw another frame.
            if node.simdOrientation != turned { node.simdOrientation = turned }
        }

        // MARK: Taps

        /// The starting field of view; pinching narrows it down to about 2.5x zoom, or widens it a little.
        private static let homeLens: CGFloat = 40

        /// Pinch zooms by narrowing the lens, stopping smoothly at the limits.
        @objc func pinched(_ gesture: UIPinchGestureRecognizer) {
            guard let lens = view?.pointOfView?.camera, gesture.scale > 0 else { return }
            lens.fieldOfView = min(max(lens.fieldOfView / gesture.scale, 16), 55)
            gesture.scale = 1
        }

        /// The part a node belongs to, if any.
        private func partOf(_ node: SCNNode) -> ControllerPart? {
            var current: SCNNode? = node
            while let checking = current {
                if let part = partOfNode[ObjectIdentifier(checking)] { return part }
                current = checking.parent
            }
            return nil
        }

        /// Two fingers slide the view; turning then circles around the new middle.
        @objc func slid(_ gesture: UIPanGestureRecognizer) {
            guard let view, let pov = view.pointOfView, view.bounds.height > 1 else { return }
            let moved = gesture.translation(in: view)
            gesture.setTranslation(.zero, in: view)
            let target = view.defaultCameraController.target
            let centre = SIMD3<Float>(target.x, target.y, target.z)
            let distance = simd_distance(pov.simdWorldPosition, centre)
            let fieldOfView = Float(pov.camera?.fieldOfView ?? 40) * .pi / 180
            // Scene units per screen point at the distance of whatever is in the middle, so the scene sticks to the
            // fingers.
            let perPoint = 2 * distance * tan(fieldOfView / 2) / Float(view.bounds.height)
            let axes = pov.simdWorldTransform
            let right = simd_normalize(SIMD3<Float>(axes.columns.0.x, axes.columns.0.y, axes.columns.0.z))
            let up = simd_normalize(SIMD3<Float>(axes.columns.1.x, axes.columns.1.y, axes.columns.1.z))
            var delta = (-Float(moved.x) * right + Float(moved.y) * up) * perPoint
            // Keep the middle of the view near the controllers, so they can't be slid off and lost.
            let limit = homeDistance * 0.45
            let next = centre + delta
            if simd_length(next) > limit { delta = simd_normalize(next) * limit - centre }
            pov.simdWorldPosition += delta
            let moved3 = centre + delta
            view.defaultCameraController.target = SCNVector3(moved3.x, moved3.y, moved3.z)
        }

        /// A double tap on empty space glides back to both controllers, framed as when the guide opened.
        @objc func doubleTapped(_ gesture: UITapGestureRecognizer) {
            guard let view else { return }
            let hits = view.hitTest(gesture.location(in: view), options: [.searchMode: SCNHitTestSearchMode.all.rawValue])
            let onPart = hits.contains { hit in
                var node: SCNNode? = hit.node
                while let current = node { if partOfNode[ObjectIdentifier(current)] != nil { return true }; node = current.parent }
                return false
            }
            guard !onPart else { return }
            appliedFocus = .console // Anything but `.both`, so the glide back runs even if the focus never changed.
            parent.state.focus = .both
            applyFocus(.both)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        /// Touches that start on the page's own bars and buttons (drawn over the 3D view) belong to them.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let view else { return true }
            let open = view.bounds.inset(by: covered(in: view))
            return open.contains(touch.location(in: view))
        }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? SCNView else { return }
            if parent.state.demoPlaying { stopDemo(); return }
            // Taps on the page's own bars and buttons (drawn over the 3D view) are theirs, not the scene's.
            let open = view.bounds.inset(by: covered(in: view))
            guard open.contains(gesture.location(in: view)) else { return }
            // Small buttons (Create, Options, Select) are easy to miss: try the spot, then a few points around it.
            let spot = gesture.location(in: view)
            let around: [CGPoint] = [.zero, CGPoint(x: 9, y: 0), CGPoint(x: -9, y: 0), CGPoint(x: 0, y: 9), CGPoint(x: 0, y: -9),
                                     CGPoint(x: 9, y: 9), CGPoint(x: -9, y: 9), CGPoint(x: 9, y: -9), CGPoint(x: -9, y: -9),
                                     CGPoint(x: 16, y: 0), CGPoint(x: -16, y: 0), CGPoint(x: 0, y: 16), CGPoint(x: 0, y: -16)]
            for offset in around {
                let point = CGPoint(x: spot.x + offset.x, y: spot.y + offset.y)
                for hit in view.hitTest(point, options: [.searchMode: SCNHitTestSearchMode.all.rawValue]) {
                    // The stage's shadow floor is named "caption" so taps pass through it.
                    if hit.node.name == "caption" { continue }
                    guard let part = partOf(hit.node) else { continue }
                    if case .dpad = part { continue }
                    if part == .menu { continue }
                    handle(part)
                    return
                }
                // A tap that hits a controller's body (not a button) stops looking further out.
                if offset == .zero, view.hitTest(point, options: nil).contains(where: { $0.node.name != "caption" }) { break }
            }
            // A tap on empty space puts a pending choice down.
            if parent.state.pick != nil { setPick(nil) }
        }

        private var shownSeat = 0

        /// Another player's controller was chosen: show and light that one.
        func seatChanged(_ seat: Int) {
            guard seat != shownSeat else { return }
            shownSeat = seat
            controllersChanged()
        }

        /// Long press on one of the player's buttons: turbo on or off.
        @objc func longPressed(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began, let view = gesture.view as? SCNView, let onTurbo = parent.onTurbo else { return }
            for hit in view.hitTest(gesture.location(in: view), options: [.searchMode: SCNHitTestSearchMode.all.rawValue]) {
                guard let part = partOf(hit.node) else { continue }
                // Turbo belongs to the console button, so it works from whatever presses it.
                guard case .modern(let source) = part, case .console(let button)? = consolePart(for: part) else { return }
                guard parent.canEdit else { parent.onLocked(); return }
                let on = parent.turbo & button.bit == 0
                onTurbo(button, on)
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                show(String(format: (on ? "Turbo on for %@" : "Turbo off for %@").localized, label(source)))
                return
            }
        }

        // MARK: Card

        /// The guide as it looks now, labels included, on a branded card for sharing.
        func renderCard() -> UIImage? {
            guard let view, view.bounds.width > 1 else { return nil }
            let scene = view.snapshot()
            // Only the band that holds the controllers, their titles and tags, so the card has no empty sky.
            var content = CGRect.null
            for rect in [snapshot?.consoleRect, snapshot?.modernRect].compactMap({ $0 }) { content = content.union(rect) }
            for label in overlay.subviews where !label.isHidden && label.alpha > 0.01 && label !== demoFinger {
                content = content.union(label.frame)
            }
            let band = content.isNull ? view.bounds
                : CGRect(x: 0, y: content.minY - 28, width: view.bounds.width, height: content.height + 56).intersection(view.bounds)
            let size = band.size
            let header: CGFloat = 92, footer: CGFloat = 56
            let card = CGSize(width: size.width, height: size.height + header + footer)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            return UIGraphicsImageRenderer(size: card, format: format).image { context in
                let cg = context.cgContext
                let colours = [UIColor(red: 0.36, green: 0.2, blue: 0.62, alpha: 1).cgColor,
                               UIColor(red: 0.05, green: 0.06, blue: 0.16, alpha: 1).cgColor,
                               UIColor(red: 0.06, green: 0.32, blue: 0.3, alpha: 1).cgColor] as CFArray
                if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colours, locations: [0, 0.55, 1]) {
                    cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: card.width, y: card.height), options: [])
                }
                cg.saveGState()
                cg.clip(to: CGRect(x: 0, y: header, width: size.width, height: size.height))
                cg.translateBy(x: 0, y: header - band.minY)
                scene.draw(in: view.bounds)
                overlay.layer.render(in: cg)
                cg.restoreGState()
                let system = parent.profile.system.name
                let kind = parent.state.kind.title.localized
                let title = String(format: "%@ on %@".localized, system, kind)
                (title as NSString).draw(at: CGPoint(x: 20, y: 22), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 26, weight: .bold), .foregroundColor: UIColor.white,
                ])
                (parent.profile.name.localized as NSString).draw(at: CGPoint(x: 20, y: 56), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: UIColor.white.withAlphaComponent(0.7),
                ])
                ("Made with Texel".localized as NSString).draw(at: CGPoint(x: 20, y: card.height - footer + 16), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: UIColor.white.withAlphaComponent(0.75),
                ])
            }
        }

        // MARK: Demo

        private var demoFinger: UIImageView?

        /// The first-run hint: a finger taps one of the player's buttons, the console glows, the finger taps the
        /// partner, and everything returns. Nothing is saved; any touch stops it.
        func runDemo() {
            guard let view, !parent.state.demoPlaying, parent.state.pick == nil else { return }
            let source: GuideSource = [.south, .east, .north, .west].first { modern.parts[.modern($0)] != nil } ?? .south
            guard let target = consolePart(for: .modern(source)) else { return }
            parent.state.demoPlaying = true
            let finger = UIImageView(image: UIImage(systemName: "hand.point.up.left.fill",
                                                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 44, weight: .regular)))
            finger.tintColor = .white
            finger.layer.shadowColor = UIColor.black.cgColor
            finger.layer.shadowOpacity = 0.45
            finger.layer.shadowRadius = 8
            finger.alpha = 0
            finger.frame.size = CGSize(width: 54, height: 54)
            finger.center = CGPoint(x: view.bounds.midX, y: view.bounds.maxY + 40)
            overlay.addSubview(finger)
            demoFinger = finger
            func point(_ part: ControllerPart) -> CGPoint? {
                guard let node = self.node(for: part) else { return nil }
                let projected = view.projectPoint(Self.centre(of: node))
                return CGPoint(x: CGFloat(projected.x), y: CGFloat(projected.y))
            }
            func tap(at spot: CGPoint, then next: @escaping () -> Void) {
                UIView.animate(withDuration: 0.7, delay: 0, options: .curveEaseInOut) {
                    finger.alpha = 1
                    // The fingertip is the image's top left.
                    finger.center = CGPoint(x: spot.x + 18, y: spot.y + 22)
                } completion: { _ in
                    UIView.animate(withDuration: 0.12, animations: { finger.transform = CGAffineTransform(scaleX: 0.82, y: 0.82) }) { _ in
                        UIView.animate(withDuration: 0.16, animations: { finger.transform = .identity }) { _ in next() }
                    }
                }
            }
            guard let first = point(.modern(source)) else { stopDemo(); return }
            tap(at: first) { [weak self] in
                guard let self, self.parent.state.demoPlaying else { return }
                self.setPick(.button(source))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { [weak self] in
                    guard let self, self.parent.state.demoPlaying, let second = point(target) else { self?.stopDemo(); return }
                    tap(at: second) { [weak self] in
                        guard let self, self.parent.state.demoPlaying else { return }
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        self.show("Tap a button, then its partner".localized)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.stopDemo() }
                    }
                }
            }
        }

        func stopDemo() {
            guard parent.state.demoPlaying || demoFinger != nil else { return }
            parent.state.demoPlaying = false
            if parent.state.pick != nil { setPick(nil) }
            let finger = demoFinger
            demoFinger = nil
            UIView.animate(withDuration: 0.25, animations: { finger?.alpha = 0 }) { _ in finger?.removeFromSuperview() }
        }

        // MARK: Picking

        /// The console's stick targets: its main stick, and its second one (on the N64, the four C buttons together).
        private func stickParts(_ stick: GuideStick) -> [ControllerPart] {
            switch stick {
            case .main:
                return console.sticks[.left] == nil ? [] : [.console(.l3)]
            case .second:
                if parent.profile.system == .n64 { return [.console(.x), .console(.a), .console(.l), .console(.r)] }
                return console.sticks[.right] == nil ? [] : [.console(.r3)]
            }
        }

        private func stickTarget(of part: ControllerPart) -> GuideStick? {
            if stickParts(.main).contains(part) { return .main }
            if stickParts(.second).contains(part) { return .second }
            return nil
        }

        private func isConsoleButton(_ button: RetroPad) -> Bool {
            parent.profile.system.assignableButtons(wii: parent.wii).contains { $0.button == button } && console.parts[.console(button)] != nil
        }

        /// A stick can be given a console stick to move, when the controller drawn has one (the Remote on its side and the
        /// Saturn's Control Pad have none).
        private var canSwapSticks: Bool { parent.onStick != nil && parent.profile.system.supportsStickSwap && !console.sticks.isEmpty }

        /// The player's controls a console button can be given to: drawn, present on the connected controller, and not
        /// Menu or the middle key (those belong to Texel's menu).
        private var assignableSources: [GuideSource] {
            GuideSource.allCases.filter { $0.isAssignable && modern.parts[.modern($0)] != nil && !parent.state.capabilities.missing.contains($0) }
        }

        /// What glows while choosing: everything the pending choice could be matched with.
        private func pickCandidates() -> [ControllerPart] {
            switch parent.state.pick {
            case .button: parent.profile.system.assignableButtons(wii: parent.wii).map { .console($0.button) }.filter { console.parts[$0] != nil }
            case .stick: stickParts(.main) + stickParts(.second)
            case .console: assignableSources.map { .modern($0) }
            case .consoleStick: [ControllerPart.modern(.l3), .modern(.r3)].filter { modern.parts[$0] != nil }
            case nil: []
            }
        }

        /// A tap on a part: completes the pending choice if it fits, otherwise starts a new one from this part.
        private func handle(_ part: ControllerPart) {
            switch (parent.state.pick, part) {
            case (.button(let source)?, .console(let button)) where isConsoleButton(button):
                finish { self.assign(source, to: button) }
                return
            case (.stick(let side)?, .console):
                if let target = stickTarget(of: part) {
                    finish { self.setStick(yours: side, moves: target) }
                    return
                }
            case (.console(let button)?, .modern(let source)) where source.isAssignable:
                finish { self.assign(source, to: button) }
                return
            case (.consoleStick(let target)?, .modern(let source)) where source == .l3 || source == .r3:
                finish { self.setStick(yours: source == .l3 ? .left : .right, moves: target) }
                return
            default:
                break
            }
            let next: GuidePick?
            switch part {
            case .modern(let source) where !source.isAssignable:
                // Menu and the middle key: say what they do, nothing to choose.
                show(source == .menu
                     ? String(format: "%@ is the game’s %@. Held, it opens Texel’s menu.".localized, label(source),
                              Self.consoleName(parent.profile.system.guideMenuTarget(wii: parent.wii), parent.profile.system, wii: parent.wii))
                     : "Open the game menu with, below, decides what this button does.".localized)
                next = nil
            case .modern(let source):
                next = (source == .l3 || source == .r3) && canSwapSticks ? .stick(source == .l3 ? .left : .right) : .button(source)
            case .console(let button):
                if canSwapSticks, button == .l3 || button == .r3, let target = stickTarget(of: part) {
                    next = .consoleStick(target)
                } else {
                    next = isConsoleButton(button) ? .console(button) : nil
                }
            case .dpad, .menu:
                next = nil
            }
            // Tapping the same part again puts the choice down.
            setPick(next == parent.state.pick ? nil : next)
        }

        private var focusBeforePick: GuideFocus?

        /// Starts or ends a choice: the camera glides to the controller to choose on, and back afterwards.
        private func setPick(_ pick: GuidePick?) {
            let state = parent.state
            if state.pick == nil, pick != nil { focusBeforePick = appliedFocus }
            state.pick = pick
            if case .button(let source)? = pick { parent.selection = source } else { parent.selection = nil }
            let focus: GuideFocus = switch pick {
            case .button?, .stick?: .console
            case .console?, .consoleStick?: .modern
            case nil: focusBeforePick ?? .both
            }
            if pick == nil { focusBeforePick = nil } else { UISelectionFeedbackGenerator().selectionChanged() }
            state.focus = focus
            applyFocus(focus)
            refresh()
        }

        /// Carries out a choice, or asks for Pro first.
        private func finish(_ change: () -> Void) {
            guard parent.canEdit else { parent.onLocked(); return }
            change()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            setPick(nil)
        }

        func perform(_ command: GuidePickCommand) {
            switch (command, parent.state.pick) {
            case (.cancel, _):
                setPick(nil)
            case (.demo, _):
                runDemo()
            case (.tune, .stick(let side)?):
                setPick(nil)
                parent.onTune?(side)
            case (.tune, .button(let source)?) where source == .l3 || source == .r3:
                setPick(nil)
                parent.onTune?(source == .l3 ? .left : .right)
            case (.refocus, _):
                // The focus button already chosen, tapped again: glide back to its framing, undoing turns and zoom.
                let focus = parent.state.focus
                appliedFocus = focus == .both ? .console : .both
                applyFocus(focus)
            case (.nothing, .button(let source)?):
                finish { self.assign(source, to: nil) }
            case (.useClick, .stick(let side)?):
                setPick(.button(side == .left ? .l3 : .r3))
            case (.useClick, .consoleStick(let target)?):
                let click: RetroPad = target == .main ? .l3 : .r3
                if isConsoleButton(click) { setPick(.console(click)) }
            default:
                break
            }
        }

        private func label(_ source: GuideSource) -> String { parent.state.kind.label(for: source).localized }

        private func name(_ button: RetroPad?) -> String {
            button.map { Self.consoleName($0, parent.profile.system, wii: parent.wii) } ?? "Nothing".localized
        }

        /// Points `source` at `button`. If exactly one other button already pressed it, the two trade places, so nothing
        /// is lost silently.
        private func assign(_ source: GuideSource, to button: RetroPad?) {
            var copy = parent.profile
            let shown = assignableSources
            let displaced = copy.guideAssign(source, to: button, among: shown)
            var note = String(format: "%@ now presses %@".localized, label(source), name(button))
            if let displaced {
                note += " · " + String(format: "%@ now presses %@".localized, label(displaced), name(copy.guideTarget(for: displaced)))
            }
            parent.onAssign(source, button, shown)
            show(note)
        }

        private func setStick(yours side: StickSide, moves target: GuideStick) {
            parent.onStick?(side, target)
            let system = parent.profile.system
            let what = target == .main ? system.mainStickName(wii: parent.wii).localized : system.secondStickName.localized
            show(String(format: (side == .left ? "Your left stick now moves the %@" : "Your right stick now moves the %@").localized, what))
        }

        private func show(_ note: String) {
            parent.state.pickNote = note
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                if self?.parent.state.pickNote == note { self?.parent.state.pickNote = nil }
            }
        }

    }
}

#if DEBUG
/// `-guideController dualSense|dualShock4|xbox|classicPad|phoneClamp|lettersBA|generic` draws that controller without one connected.
/// `-guideHold south,dpad.up,menu,stick.left.up,stick.right.right` pretends those are held.
enum TestHooks {
    static let kind: ModernControllerKind? = value("-guideController").flatMap(ModernControllerKind.init(rawValue:))
    static let camera = value("-guideCamera")
    /// `-guidePlayers dualSense,xbox` pretends those controllers are connected, one per seat.
    static let players: [ModernControllerKind]? = value("-guidePlayers").map { $0.split(separator: ",").compactMap { ModernControllerKind(rawValue: String($0)) } }
    static let spin = ProcessInfo.processInfo.arguments.contains("-guideSpin")
    static let stats = ProcessInfo.processInfo.arguments.contains("-guideStats")
    /// `-guideFocus console|yours` starts the camera on one controller.
    static let focus: GuideFocus? = switch value("-guideFocus") {
    case "console": .console
    case "yours": .modern
    default: nil
    }
    /// `-guideTune left|right` opens that stick's tuner; `-guideShortcuts` opens the shortcuts page, and
    /// `-guideShortcutCapture saveState|loadState` its card for choosing one.
    static let tune: StickSide? = switch value("-guideTune") {
    case "left": .left
    case "right": .right
    default: nil
    }
    static let shortcuts = ProcessInfo.processInfo.arguments.contains("-guideShortcuts")
    static let shortcutCapture = value("-guideShortcutCapture").flatMap(HotkeyAction.init(rawValue:))
    /// `-guideSaturn3D` draws the Saturn's 3D Control Pad instead of its Control Pad.
    static let saturn3DPad = ProcessInfo.processInfo.arguments.contains("-guideSaturn3D")
    /// `-guideWii nunchuk|sideways|classic` draws that Wii controller, whatever the game is set to.
    static let wii = value("-guideWii").flatMap(WiiController.init(rawValue:))
    /// `-guidePick south` shows the card for a choice in progress on that button; `-guideTipOpen` opens the how-to
    /// card in the sideways column.
    static let pick = value("-guidePick").flatMap(GuideSource.init(rawValue:))
    static let tipOpen = ProcessInfo.processInfo.arguments.contains("-guideTipOpen")

    static let held: (parts: Set<ControllerPart>, left: SIMD2<Float>, right: SIMD2<Float>)? = {
        guard let list = value("-guideHold") else { return nil }
        var parts: Set<ControllerPart> = []
        var left = SIMD2<Float>.zero, right = SIMD2<Float>.zero
        for item in list.split(separator: ",").map(String.init) {
            if let source = GuideSource(rawValue: item) { parts.insert(.modern(source)); continue }
            if item == "menu" { parts.insert(.menu); continue }
            let pieces = item.split(separator: ".").map(String.init)
            let direction: SIMD2<Float> = switch pieces.last {
            case "up": [0, 1]
            case "down": [0, -1]
            case "left": [-1, 0]
            case "right": [1, 0]
            default: .zero
            }
            if pieces.first == "dpad", let last = pieces.last {
                let map: [String: DpadDirection] = ["up": .up, "down": .down, "left": .left, "right": .right]
                let sources: [DpadDirection: GuideSource] = [.up: .dpadUp, .down: .dpadDown, .left: .dpadLeft, .right: .dpadRight]
                if let arm = map[last], let source = sources[arm] { parts.insert(.modern(source)) }
            } else if pieces.count == 3, pieces[0] == "stick" {
                if pieces[1] == "left" { left = direction } else { right = direction }
            }
        }
        return (parts, left, right)
    }()

    private static func value(_ flag: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
}
#endif

private extension ControllerPart {
    var isConsole: Bool { if case .console = self { true } else { false } }
}

private extension GuideSource {
    var isShoulder: Bool { self == .l1 || self == .r1 || self == .l2 || self == .r2 }
}

/// A view that lets touches through to the 3D view except where a tag is.
final class PassthroughView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// A name pill drawn over the 3D view.
final class TagLabel: UILabel {
    enum Style { case plain, accent, current, title }

    var style: Style { didSet { if style != oldValue { apply() } } }

    init(style: Style) {
        self.style = style
        super.init(frame: .zero)
        textAlignment = .center
        layer.masksToBounds = true
        isUserInteractionEnabled = style != .title
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func apply() {
        switch style {
        case .plain:
            font = .systemFont(ofSize: 11, weight: .bold)
            textColor = .white
            backgroundColor = UIColor.black.withAlphaComponent(0.62)
            layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
            layer.borderWidth = 1
        case .current:
            font = .systemFont(ofSize: 12, weight: .bold)
            textColor = UIColor(red: 0.16, green: 0.1, blue: 0, alpha: 1)
            backgroundColor = MappingSceneView.Coordinator.currentColor
            layer.borderColor = UIColor.white.withAlphaComponent(0.5).cgColor
            layer.borderWidth = 1
        case .accent:
            font = .systemFont(ofSize: 12, weight: .bold)
            textColor = .white
            backgroundColor = UIColor(Theme.v)
            layer.borderColor = UIColor.white.withAlphaComponent(0.5).cgColor
            layer.borderWidth = 1
        case .title:
            font = .systemFont(ofSize: 13, weight: .heavy)
            textColor = UIColor.white.withAlphaComponent(0.85)
            backgroundColor = .clear
            layer.borderWidth = 0
        }
        invalidateIntrinsicContentSize()
    }

    override var text: String? {
        didSet { if text != oldValue { measured = nil; invalidateIntrinsicContentSize() } }
    }

    /// The overlay asks for every tag's size each time it lays out, so the text is measured once per change.
    private var measured: CGSize?

    override func invalidateIntrinsicContentSize() {
        measured = nil
        super.invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: CGSize {
        if let measured { return measured }
        let base = super.intrinsicContentSize
        let size = style == .title ? CGSize(width: base.width + 8, height: base.height + 4)
            : CGSize(width: base.width + 16, height: base.height + 8)
        layer.cornerRadius = style == .title ? 0 : size.height / 2
        measured = size
        return size
    }
}

/// The nodes and local points the render thread projects for the overlay. Built on the main thread, then only read.
nonisolated final class ProjectionPlan: @unchecked Sendable {
    struct Anchor {
        let node: SCNNode
        let local: SCNVector3
        let marker: SCNNode?
        let markerLocal: SCNVector3
    }

    let console: (node: SCNNode, corners: [SCNVector3])
    let modern: (node: SCNNode, corners: [SCNVector3])
    let anchors: [GuideSource: Anchor]
    let consoleTag: (node: SCNNode, local: SCNVector3)?

    init(console: (node: SCNNode, corners: [SCNVector3]), modern: (node: SCNNode, corners: [SCNVector3]),
         anchors: [GuideSource: Anchor], consoleTag: (node: SCNNode, local: SCNVector3)?) {
        self.console = console
        self.modern = modern
        self.anchors = anchors
        self.consoleTag = consoleTag
    }
}

/// Where the overlay's points landed on screen in one rendered frame.
nonisolated struct ProjectionSnapshot: Equatable, Sendable {
    var consoleRect: CGRect?
    var modernRect: CGRect?
    var anchors: [GuideSource: CGPoint?]
    var consoleTag: CGPoint?
    var eye: simd_float4x4
    /// The camera's field of view in degrees; narrower than the starting 40 means zoomed in.
    var lens: CGFloat = 40
}
