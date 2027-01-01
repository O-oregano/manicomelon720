#if os(iOS)
import SwiftUI
import UIKit

/// Controller navigation for screens made of SwiftUI forms and lists: Settings and every page it pushes. "Be able to
/// navigate the settings of the emulator with a controller" (Hernan, 1.0.10).
///
/// Settings has dozens of rows of every kind (switches, choices, pages, buttons, rows other screens provide), so instead
/// of a focus state per row the navigator works on what SwiftUI draws: each form is a `UICollectionView`, and each row
/// one of its items. The d-pad and the left stick move a ring from row to row (rows with nothing to do are passed over),
/// L1 and R1 jump to the next or the previous section, A does what a tap on the row does, and B goes back a page,
/// closes a sheet opened from a page, or closes the screen at its first page. A new row gets all of this without any
/// code of its own.
///
/// - A switch flips; left and right turn it off and on (mirrored in right-to-left languages, as the switch is).
/// - A choice (`Picker`) is shown as a page of options while a controller is connected (`.navigationLink` style): a
///   menu can't be driven by a controller. The ring starts on the option in force.
/// - A segmented choice steps through its segments with A, left and right.
/// - A text field gets the keyboard; typing is left to the keyboard. B, or any move, puts the keyboard away.
/// - A row whose tap can't be repeated this way (a menu) says what A does with `padFormAction` or `padFormOptions`.
/// - A page that isn't a list (a long text) scrolls with up and down, and by a screen with L1 and R1.
/// - System screens that can't be driven by a controller (Files, share sheets, alerts) close with B.
@MainActor
final class PadFormNavigator {
    /// A view inside the screen, to find its view controllers from.
    weak var anchor: UIView?
    /// Closes the screen (B on its first page).
    var close: () -> Void = {}
    /// Shows a row's controller options (`padFormOptions`).
    var showOptions: (PadOptionsMenu) -> Void = { _ in }

    /// The ring stays hidden until the controller is used, as on the game page: the first press shows it.
    private(set) var revealed = false
    private let ring = PadFormRing()
    /// Where the ring is on each page, so coming back to a page puts it where it was.
    private let places = NSMapTable<UIViewController, Place>.weakToStrongObjects()
    private var observations: [NSKeyValueObservation] = []
    private weak var observedList: UICollectionView?

    final class Place {
        var column: Int
        var item: IndexPath
        /// A segmented choice above the lists (a page's view switch), instead of a row.
        weak var control: UISegmentedControl?
        init(column: Int, item: IndexPath) {
            self.column = column
            self.item = item
        }
        init(control: UISegmentedControl) {
            column = -1
            item = IndexPath(item: 0, section: 0)
            self.control = control
        }
    }

    /// The page under the controller: its lists in reading order, or the scroll view of a page that has no list.
    struct Page {
        let controller: UIViewController
        let navigation: UINavigationController?
        let lists: [UICollectionView]
        let scroll: UIScrollView?
        /// Segmented choices outside the lists, top to bottom (Controller mapping's List and 3D switch).
        let controls: [UISegmentedControl]
    }

    // MARK: Commands

    func handle(_ command: PadCommand) {
        guard let page = currentPage() else {
            if command == .back { close() }
            return
        }
        if ControllerManager.isEditingText {
            // Typing belongs to the keyboard; any controller press puts it away first.
            anchor?.window?.endEditing(true)
            if command == .back { return }
        }
        if command == .back {
            goBack(from: page)
            return
        }
        guard !page.lists.isEmpty || !page.controls.isEmpty else {
            scroll(page.scroll, command)
            return
        }
        guard revealed, let place = place(on: page) else {
            revealed = true
            if let place = place(on: page) { show(place, on: page, animated: true) }
            return
        }
        if let control = place.control {
            handle(command, on: control, page: page)
            return
        }
        let list = page.lists[place.column]
        switch command {
        case .up, .down:
            let forward = command == .down
            if let next = step(from: place, on: page, forward: forward),
               next.column != place.column || !isFar(page.lists[next.column], next.item, forward: forward) {
                move(to: next, on: page)
            } else if !forward, place.column == 0, let control = page.controls.last,
                      list.contentOffset.y <= -list.adjustedContentInset.top + 1 {
                // Above the first row: a segmented choice at the top of the page.
                move(to: Place(control: control), on: page)
            } else {
                // Long text before the next row (a footer, a guide), or none after the last row: the list scrolls on
                // part of a screen, so everything in between can be read.
                scrollStep(list, forward: forward)
            }
        case .left, .right:
            let forward = (command == .right) != (list.effectiveUserInterfaceLayoutDirection == .rightToLeft)
            if !adjust(list, place.item, forward: forward) {
                // Two lists side by side (a form split in two columns in landscape): left and right go across.
                let columns = visualColumns(page)
                if let at = columns.firstIndex(of: place.column) {
                    let target = at + (command == .right ? 1 : -1)
                    if columns.indices.contains(target), let first = firstRow(in: page, column: columns[target], from: nil, forward: true) {
                        move(to: first, on: page)
                    }
                }
            }
        case .previousTab, .nextTab:
            if let next = sectionJump(from: place, on: page, forward: command == .nextTab) { move(to: next, on: page) }
        case .confirm, .options:
            activate(list, place.item)
        default: break
        }
        #if DEBUG
        if let place = self.place(on: page), place.control == nil {
            let list = page.lists[place.column]
            NSLog("texel-test formPad %@ page=%@ column=%d row=%d.%d kind=%@", "\(command)", "\(type(of: page.controller))",
                  place.column, place.item.section, place.item.item,
                  kind(list, place.item).map { String("\($0)".prefix { $0 != "(" }) } ?? "none")
        }
        #endif
    }

    /// A segmented choice outside the lists: left and right (and A) step through it, up and down leave it.
    private func handle(_ command: PadCommand, on control: UISegmentedControl, page: Page) {
        let forward = (command == .right) != (control.effectiveUserInterfaceLayoutDirection == .rightToLeft)
        let index = page.controls.firstIndex(of: control) ?? 0
        switch command {
        case .left, .right:
            step(control, by: forward ? 1 : -1, wrapping: false)
        case .confirm, .options:
            step(control, by: 1, wrapping: true)
        case .up:
            if index > 0 { move(to: Place(control: page.controls[index - 1]), on: page) }
        case .down:
            if index + 1 < page.controls.count {
                move(to: Place(control: page.controls[index + 1]), on: page)
            } else if !page.lists.isEmpty, let first = firstRow(in: page, column: 0, from: nil, forward: true) {
                move(to: first, on: page)
            }
        default: break
        }
    }

    private func step(_ segments: UISegmentedControl, by step: Int, wrapping: Bool) {
        let count = segments.numberOfSegments
        guard count > 0 else { return }
        var target = segments.selectedSegmentIndex + step
        if wrapping { target = (target + count) % count }
        guard target >= 0, target < count, target != segments.selectedSegmentIndex else { return }
        segments.selectedSegmentIndex = target
        segments.sendActions(for: .valueChanged)
    }

    private weak var shownPage: UIViewController?

    /// Called a few times a second while the screen is up: a page that was pushed, popped or closed by touch or by A gets
    /// the ring at once, without waiting for the next press.
    func follow() {
        guard revealed else { return }
        guard let page = currentPage() else { return }
        guard page.controller !== shownPage else { return }
        shownPage = page.controller
        if page.lists.isEmpty && page.controls.isEmpty {
            ring.removeFromSuperview()
        } else if let place = place(on: page) {
            show(place, on: page, animated: true)
        }
    }

    /// Settings went away: the next time it opens the ring starts hidden again.
    func reset() {
        revealed = false
        ring.removeFromSuperview()
        observations = []
        observedList = nil
    }

    // MARK: Pages

    func currentPage() -> Page? {
        guard let anchor, let start = anchor.texelViewController else { return nil }
        var top = start
        while let parent = top.parent { top = parent }
        while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
        let navigation = top as? UINavigationController ?? Self.firstNavigation(in: top)
        let controller = navigation?.topViewController ?? top
        guard let view = controller.viewIfLoaded, view.window != nil else { return nil }
        var lists: [UICollectionView] = []
        var scrolls: [UIScrollView] = []
        var controls: [UISegmentedControl] = []
        Self.collect(view, lists: &lists, scrolls: &scrolls, controls: &controls)
        lists.sort { Self.readingOrder($0, $1) }
        controls.sort { $0.convert($0.bounds, to: nil).minY < $1.convert($1.bounds, to: nil).minY }
        let scroll = scrolls.max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
        return Page(controller: controller, navigation: navigation, lists: lists, scroll: scroll, controls: controls)
    }

    private static func firstNavigation(in controller: UIViewController) -> UINavigationController? {
        for child in controller.children {
            if let navigation = child as? UINavigationController, navigation.viewIfLoaded?.window != nil { return navigation }
            if let found = firstNavigation(in: child) { return found }
        }
        return nil
    }

    /// The visible lists of a page, its other scroll views and segmented choices. A list's own subviews aren't searched.
    private static func collect(_ view: UIView, lists: inout [UICollectionView], scrolls: inout [UIScrollView],
                                controls: inout [UISegmentedControl]) {
        guard !view.isHidden, view.alpha > 0.01 else { return }
        if let control = view as? UISegmentedControl, control.isEnabled, Self.isOnScreen(control) {
            controls.append(control)
            return
        }
        if let list = view as? UICollectionView, list.bounds.height > 60, list.bounds.width > 60,
           list.numberOfSections > 0, Self.isOnScreen(list) {
            lists.append(list)
            return
        }
        if let scroll = view as? UIScrollView, scroll.bounds.height > 60, Self.isOnScreen(scroll),
           scroll.isScrollEnabled, !(scroll is UITextView) {
            scrolls.append(scroll)
        }
        for subview in view.subviews { collect(subview, lists: &lists, scrolls: &scrolls, controls: &controls) }
    }

    private static func isOnScreen(_ view: UIView) -> Bool {
        guard let window = view.window else { return false }
        return view.convert(view.bounds, to: window).intersects(window.bounds)
    }

    private static func readingOrder(_ a: UIView, _ b: UIView) -> Bool {
        let frameA = a.convert(a.bounds, to: nil), frameB = b.convert(b.bounds, to: nil)
        let rightToLeft = a.effectiveUserInterfaceLayoutDirection == .rightToLeft
        return rightToLeft ? frameA.midX > frameB.midX : frameA.midX < frameB.midX
    }

    /// Column indices from left to right on screen.
    private func visualColumns(_ page: Page) -> [Int] {
        page.lists.indices.sorted { page.lists[$0].convert(page.lists[$0].bounds, to: nil).midX < page.lists[$1].convert(page.lists[$1].bounds, to: nil).midX }
    }

    /// B: back a page; at a sheet's first page, the sheet closes (a sheet a page opened, or a system screen such as a
    /// share sheet or an alert, which has no controller support of its own); at the screen's first page, the screen.
    private func goBack(from page: Page) {
        if let navigation = page.navigation, navigation.viewControllers.count > 1 {
            navigation.popViewController(animated: true)
            return
        }
        let root = anchor?.texelViewController.map { controller in
            var top = controller
            while let parent = top.parent { top = parent }
            return top
        }
        let shown = page.navigation ?? page.controller
        var presented = shown
        while let parent = presented.parent { presented = parent }
        if presented !== root, presented.presentingViewController != nil {
            presented.dismiss(animated: true)
            return
        }
        close()
    }

    // MARK: Focus

    private func place(on page: Page) -> Place? {
        if let place = places.object(forKey: page.controller) {
            if let control = place.control, page.controls.contains(control) { return place }
            if place.control == nil, page.lists.indices.contains(place.column), Self.exists(place.item, in: page.lists[place.column]) {
                return place
            }
        }
        // A new page: the option in force on a page of options, otherwise the first row that does something.
        for column in page.lists.indices {
            if let chosen = chosenRow(in: page.lists[column]) {
                let place = Place(column: column, item: chosen)
                places.setObject(place, forKey: page.controller)
                return place
            }
        }
        guard let first = page.lists.isEmpty ? page.controls.first.map(Place.init(control:))
                : firstRow(in: page, column: 0, from: nil, forward: true) else { return nil }
        places.setObject(first, forKey: page.controller)
        return first
    }

    private static func exists(_ item: IndexPath, in list: UICollectionView) -> Bool {
        item.section < list.numberOfSections && item.item < list.numberOfItems(inSection: item.section)
    }

    private func move(to place: Place, on page: Page) {
        places.setObject(place, forKey: page.controller)
        show(place, on: page, animated: true)
    }

    private func show(_ place: Place, on page: Page, animated: Bool) {
        shownPage = page.controller
        if let control = place.control {
            placeRing(around: control)
            return
        }
        let list = page.lists[place.column]
        reveal(list, place.item, animated: animated)
        placeRing(in: list, at: place.item)
    }

    /// The next row that does something, up or down, continuing into the next column.
    private func step(from place: Place, on page: Page, forward: Bool) -> Place? {
        if let next = firstRow(in: page, column: place.column, from: place.item, forward: forward) { return next }
        let column = place.column + (forward ? 1 : -1)
        guard page.lists.indices.contains(column) else { return nil }
        return firstRow(in: page, column: column, from: nil, forward: forward)
    }

    private func sectionJump(from place: Place, on page: Page, forward: Bool) -> Place? {
        let list = page.lists[place.column]
        var section = place.item.section + (forward ? 1 : -1)
        while section >= 0 && section < list.numberOfSections {
            if let row = firstRow(in: page, column: place.column, from: IndexPath(item: -1, section: section), forward: true),
               row.item.section == section {
                return row
            }
            section += forward ? 1 : -1
        }
        return step(from: place, on: page, forward: forward).flatMap { $0.column != place.column ? $0 : nil }
    }

    /// The first row after (or before) `start` that does something. Rows far down the list aren't drawn yet, so the
    /// list is scrolled to each one to look at it, then put back where it was: the move itself is animated after.
    private func firstRow(in page: Page, column: Int, from start: IndexPath?, forward: Bool) -> Place? {
        let list = page.lists[column]
        let saved = list.contentOffset
        defer {
            if list.contentOffset != saved { list.setContentOffset(saved, animated: false) }
        }
        var item = start ?? (forward ? IndexPath(item: -1, section: 0) : Self.end(of: list))
        for _ in 0..<400 {
            guard let next = Self.neighbour(of: item, in: list, forward: forward) else { return nil }
            item = next
            if isActionable(list, item) { return Place(column: column, item: item) }
        }
        return nil
    }

    private static func end(of list: UICollectionView) -> IndexPath {
        IndexPath(item: list.numberOfItems(inSection: max(list.numberOfSections - 1, 0)), section: max(list.numberOfSections - 1, 0))
    }

    private static func neighbour(of item: IndexPath, in list: UICollectionView, forward: Bool) -> IndexPath? {
        var section = item.section, index = item.item + (forward ? 1 : -1)
        while section >= 0 && section < list.numberOfSections {
            let count = list.numberOfItems(inSection: section)
            if index >= 0 && index < count { return IndexPath(item: index, section: section) }
            section += forward ? 1 : -1
            guard section >= 0 && section < list.numberOfSections else { return nil }
            index = forward ? 0 : list.numberOfItems(inSection: section) - 1
        }
        return nil
    }

    /// The cell of a row, drawing it first if it is off screen.
    private func cell(_ list: UICollectionView, _ item: IndexPath) -> UICollectionViewCell? {
        if let cell = list.cellForItem(at: item) { return cell }
        guard let frame = list.layoutAttributesForItem(at: item)?.frame else { return nil }
        let height = list.bounds.height - list.adjustedContentInset.top - list.adjustedContentInset.bottom
        list.setContentOffset(CGPoint(x: list.contentOffset.x, y: clampedOffset(list, frame.midY - list.adjustedContentInset.top - height / 2)),
                              animated: false)
        list.layoutIfNeeded()
        return list.cellForItem(at: item)
    }

    private func clampedOffset(_ list: UIScrollView, _ y: CGFloat) -> CGFloat {
        let inset = list.adjustedContentInset
        let maximum = max(list.contentSize.height + inset.bottom - list.bounds.height, -inset.top)
        return min(max(y, -inset.top), maximum)
    }

    /// The list scrolls so the row is in the middle, as Game settings does.
    private func reveal(_ list: UICollectionView, _ item: IndexPath, animated: Bool) {
        guard let frame = list.layoutAttributesForItem(at: item)?.frame else { return }
        let inset = list.adjustedContentInset
        let height = list.bounds.height - inset.top - inset.bottom
        let target = clampedOffset(list, frame.midY - inset.top - height / 2)
        if abs(target - list.contentOffset.y) > 0.5 {
            list.setContentOffset(CGPoint(x: list.contentOffset.x, y: target), animated: animated)
        }
    }

    /// Whether a row is more than half a screen past the visible part of the list.
    private func isFar(_ list: UICollectionView, _ item: IndexPath, forward: Bool) -> Bool {
        guard let frame = list.layoutAttributesForItem(at: item)?.frame else { return false }
        let inset = list.adjustedContentInset
        let top = list.contentOffset.y + inset.top
        let height = list.bounds.height - inset.top - inset.bottom
        return forward ? frame.minY - (top + height) > height / 2 : top - frame.maxY > height / 2
    }

    private func scrollStep(_ list: UICollectionView, forward: Bool) {
        let height = list.bounds.height - list.adjustedContentInset.top - list.adjustedContentInset.bottom
        let target = clampedOffset(list, list.contentOffset.y + (forward ? 0.6 : -0.6) * height)
        list.setContentOffset(CGPoint(x: list.contentOffset.x, y: target), animated: true)
    }

    /// A page without a list: up and down scroll a third of the screen, L1 and R1 a whole screen.
    private func scroll(_ scroll: UIScrollView?, _ command: PadCommand) {
        guard let scroll else { return }
        let page = scroll.bounds.height - scroll.adjustedContentInset.top - scroll.adjustedContentInset.bottom
        let step: CGFloat = switch command {
        case .up: -page / 3
        case .down: page / 3
        case .previousTab: -page * 0.9
        case .nextTab: page * 0.9
        default: 0
        }
        guard step != 0 else { return }
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: clampedOffset(scroll, scroll.contentOffset.y + step)), animated: true)
    }

    // MARK: Rows

    /// What a row offers the controller.
    private enum Kind {
        case marked(PadFormRowMarker)
        case toggle(UISwitch)
        case segments(UISegmentedControl)
        case text(UIView)
        /// A tap on the row does it (a page, a button, a choice).
        case tap
        /// Only through accessibility (a button inside a row that isn't a button itself).
        case element(NSObject)
    }

    private func kind(_ list: UICollectionView, _ item: IndexPath) -> Kind? {
        guard let cell = cell(list, item) else { return nil }
        if let marker = cell.texelFirstSubview(of: PadFormRowMarker.self), marker.action != nil || marker.options != nil {
            return .marked(marker)
        }
        if let toggle = cell.texelFirstSubview(of: UISwitch.self), toggle.isEnabled { return .toggle(toggle) }
        if let segments = cell.texelFirstSubview(of: UISegmentedControl.self), segments.isEnabled { return .segments(segments) }
        if let field = cell.texelFirstSubview(of: UITextField.self), field.isEnabled { return .text(field) }
        if let text = cell.texelFirstSubview(of: UITextView.self), text.isEditable { return .text(text) }
        if list.delegate?.collectionView?(list, shouldHighlightItemAt: item) == true { return .tap }
        if let element = Self.actionableElement(in: cell) { return .element(element) }
        return nil
    }

    private func isActionable(_ list: UICollectionView, _ item: IndexPath) -> Bool { kind(list, item) != nil }

    /// A button or link inside the row, through accessibility.
    private static func actionableElement(in root: NSObject, depth: Int = 0) -> NSObject? {
        guard depth < 12 else { return nil }
        if root.isAccessibilityElement {
            let traits = root.accessibilityTraits
            if traits.contains(.notEnabled) { return nil }
            return traits.contains(.button) || traits.contains(.link) || traits.contains(.adjustable) ? root : nil
        }
        let children = (root.accessibilityElements as? [NSObject]) ?? (root as? UIView)?.subviews ?? []
        for child in children {
            if let found = actionableElement(in: child, depth: depth + 1) { return found }
        }
        return nil
    }

    /// The row holding the option in force, on a page of options: the one marked with `padFormChosen`.
    private func chosenRow(in list: UICollectionView) -> IndexPath? {
        guard list.numberOfSections == 1, list.numberOfItems(inSection: 0) <= 80 else { return nil }
        let saved = list.contentOffset
        defer {
            if list.contentOffset != saved { list.setContentOffset(saved, animated: false) }
        }
        for index in 0..<list.numberOfItems(inSection: 0) {
            let item = IndexPath(item: index, section: 0)
            if cell(list, item)?.texelFirstSubview(of: PadFormRowMarker.self)?.chosen == true { return item }
        }
        return nil
    }

    private func activate(_ list: UICollectionView, _ item: IndexPath) {
        // The option already in force: nothing changes, so the page of options just closes, as Game settings' lists do.
        if list.cellForItem(at: item)?.texelFirstSubview(of: PadFormRowMarker.self)?.chosen == true,
           let navigation = currentPage()?.navigation, navigation.viewControllers.count > 1 {
            navigation.popViewController(animated: true)
            return
        }
        switch kind(list, item) {
        case .marked(let marker):
            if let options = marker.options?() { showOptions(options) } else { marker.action?() }
        case .toggle(let toggle):
            toggle.setOn(!toggle.isOn, animated: true)
            toggle.sendActions(for: .valueChanged)
        case .segments(let segments):
            let count = segments.numberOfSegments
            guard count > 0 else { return }
            segments.selectedSegmentIndex = (segments.selectedSegmentIndex + 1) % count
            segments.sendActions(for: .valueChanged)
        case .text(let field):
            field.becomeFirstResponder()
        case .tap:
            // SwiftUI runs a button row's action as the row's primary action, and opens a link row's page when the row
            // is selected; each does nothing for the other kind of row, so A does both, as a tap would.
            let delegate = list.delegate
            if delegate?.collectionView?(list, canPerformPrimaryActionForItemAt: item) == true {
                delegate?.collectionView?(list, performPrimaryActionForItemAt: item)
            }
            if delegate?.collectionView?(list, shouldSelectItemAt: item) ?? true {
                list.selectItem(at: item, animated: false, scrollPosition: [])
                delegate?.collectionView?(list, didSelectItemAt: item)
                // A button row stays selected (grey) after that; a link row's page clears it when it closes.
                let shown = currentPage()?.controller
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self, weak list, weak shown] in
                    guard let self, let list, self.currentPage()?.controller === shown,
                          list.indexPathsForSelectedItems?.contains(item) == true else { return }
                    list.deselectItem(at: item, animated: true)
                }
            }
        case .element(let element):
            element.accessibilityActivate()
        case nil:
            break
        }
        // Rows can appear or move after a change (a switch that shows more settings).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.refreshRing() }
    }

    /// Left and right change a switch or a segmented choice in place. Returns false for other rows.
    private func adjust(_ list: UICollectionView, _ item: IndexPath, forward: Bool) -> Bool {
        switch kind(list, item) {
        case .toggle(let toggle):
            if toggle.isOn != forward {
                toggle.setOn(forward, animated: true)
                toggle.sendActions(for: .valueChanged)
            }
            return true
        case .segments(let segments):
            let target = segments.selectedSegmentIndex + (forward ? 1 : -1)
            if target >= 0 && target < segments.numberOfSegments {
                segments.selectedSegmentIndex = target
                segments.sendActions(for: .valueChanged)
            }
            return true
        default:
            return false
        }
    }

    // MARK: Ring

    private func placeRing(in list: UICollectionView, at item: IndexPath) {
        if ring.superview !== list {
            ring.removeFromSuperview()
            list.addSubview(ring)
        }
        if observedList !== list {
            observedList = list
            // The ring follows the row when the list changes under it (rows added, the screen turned).
            observations = [
                list.observe(\.contentSize) { [weak self] _, _ in MainActor.assumeIsolated { self?.refreshRing() } },
                list.observe(\.bounds) { [weak self] list, _ in
                    MainActor.assumeIsolated { if self?.ring.bounds.width != list.bounds.width { self?.refreshRing() } }
                },
            ]
        }
        ring.item = item
        ring.control = nil
        refreshRing()
    }

    private func placeRing(around control: UISegmentedControl) {
        guard let holder = control.superview else { return }
        if ring.superview !== holder {
            ring.removeFromSuperview()
            holder.addSubview(ring)
        }
        observations = []
        observedList = nil
        ring.control = control
        ring.item = nil
        refreshRing()
    }

    private func refreshRing() {
        guard revealed else { return }
        if let control = ring.control {
            ring.isHidden = false
            ring.frame = control.frame.insetBy(dx: -5, dy: -5)
            ring.superview?.bringSubviewToFront(ring)
            return
        }
        guard let list = ring.superview as? UICollectionView, let item = ring.item else { return }
        guard Self.exists(item, in: list), let frame = list.layoutAttributesForItem(at: item)?.frame else {
            ring.isHidden = true
            return
        }
        ring.isHidden = false
        ring.frame = frame
        list.bringSubviewToFront(ring)
    }
}

/// The focus ring over a row: Texel's accent ring with the faint accent fill Game settings uses for its focused row.
final class PadFormRing: UIView {
    var item: IndexPath?
    weak var control: UISegmentedControl?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        #if DEBUG
        // UI tests find the ring and compare its frame with the row's (PadFormUITests); VoiceOver has its own focus.
        isAccessibilityElement = ProcessInfo.processInfo.arguments.contains("-simulateController")
        accessibilityIdentifier = "padForm.ring"
        #else
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        #endif
        backgroundColor = UIColor(Theme.brand).withAlphaComponent(0.16)
        layer.borderColor = UIColor(Theme.brand).cgColor
        layer.borderWidth = 3
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        layer.zPosition = 1000
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// Marks a row whose controller action isn't a tap on it (`padFormAction`, `padFormOptions`).
final class PadFormRowMarker: UIView {
    var action: (() -> Void)?
    var options: (() -> PadOptionsMenu)?
    /// The option in force, on a page of options (`padFormChosen`).
    var chosen = false
}

private struct PadFormRowMarkerView: UIViewRepresentable {
    var action: (() -> Void)?
    var options: (() -> PadOptionsMenu)?
    var chosen = false

    func makeUIView(context: Context) -> PadFormRowMarker {
        let view = PadFormRowMarker()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: PadFormRowMarker, context: Context) {
        view.action = action
        view.options = options
        view.chosen = chosen
    }
}

private struct PadFormAnchor: UIViewRepresentable {
    let navigator: PadFormNavigator

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        navigator.anchor = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { navigator.anchor = view }
}

/// Puts a screen's forms under the controller (`PadFormNavigator`).
private struct PadFormNavigation: ViewModifier {
    let id: String
    let close: () -> Void
    @Environment(ControllerManager.self) private var pad
    @State private var navigator = PadFormNavigator()
    @State private var options: PadOptionsMenu?
    @State private var follower: Timer?
    /// Choices shown as pages instead of pop-up menus. A menu can't be driven by a controller; a page of options can.
    /// Pages when a controller is connected and was the last thing used (a finger keeps menus even with a controller
    /// paired, Hernan 19 Dec 2026). Once pages, the screen keeps them until it closes (`keepsPages`): switching back
    /// would rebuild the form under the player's finger. Read straight from the controller manager, so the first
    /// drawing is already right and nothing is rebuilt as the screen opens.
    @State private var keepsPages = false
    private var pages: Bool { pad.isConnected && (pad.lastInputWasPad || keepsPages) }

    func body(content: Content) -> some View {
        Group {
            if pages {
                content.pickerStyle(.navigationLink)
            } else {
                content
            }
        }
        .onChange(of: pad.lastInputWasPad) { _, viaPad in
            if viaPad { keepsPages = true }
        }
        .onChange(of: pad.isConnected) { _, connected in
            if !connected { keepsPages = false }
        }
        .padOptions($options)
        .background(PadFormAnchor(navigator: navigator).frame(width: 0, height: 0).accessibilityHidden(true))
        // iPadOS moves its own focus with a controller too; here Texel's ring is the only one.
        .background(ControllerEventsToGame().frame(width: 0, height: 0).accessibilityHidden(true))
        .onAppear {
            keepsPages = pad.lastInputWasPad
            navigator.close = close
            navigator.showOptions = { options = $0 }
            pad.push(id) { [navigator] in navigator.handle($0) }
            follower = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [navigator] _ in
                MainActor.assumeIsolated { navigator.follow() }
            }
        }
        .onDisappear {
            follower?.invalidate()
            follower = nil
            pad.pop(id)
            navigator.reset()
        }
    }
}

extension View {
    /// The controller moves through this screen's forms and lists, and the pages and sheets they open
    /// (`PadFormNavigator`). B on the first page calls `close`.
    func padNavigatesForms(_ id: String, close: @escaping () -> Void) -> some View {
        modifier(PadFormNavigation(id: id, close: close))
    }

    /// In a form under the controller (`padNavigatesForms`), what A does on this row instead of a tap.
    func padFormAction(_ action: @escaping () -> Void) -> some View {
        background(PadFormRowMarkerView(action: action, options: nil).accessibilityHidden(true))
    }

    /// In a form under the controller, A on this row shows these options as Texel's controller menu: for a row that is a
    /// menu, which a controller can't open.
    func padFormOptions(_ options: @escaping () -> PadOptionsMenu) -> some View {
        background(PadFormRowMarkerView(action: nil, options: options).accessibilityHidden(true))
    }

    /// Marks the option in force in a choice's list of options, where the ring starts when a controller opens the
    /// choice (otherwise on the first option). SwiftUI draws the checkmark itself, out of the navigator's sight.
    func padFormChosen(_ chosen: Bool) -> some View {
        background(PadFormRowMarkerView(chosen: chosen).accessibilityHidden(true))
    }
}

extension UIView {
    /// The view controller this view belongs to.
    var texelViewController: UIViewController? {
        var responder: UIResponder? = self
        while let next = responder?.next {
            if let controller = next as? UIViewController { return controller }
            responder = next
        }
        return nil
    }

    func texelFirstSubview<T: UIView>(of type: T.Type) -> T? {
        for subview in subviews {
            if let match = subview as? T, !match.isHidden { return match }
            if let found = subview.texelFirstSubview(of: type) { return found }
        }
        return nil
    }
}
#endif
