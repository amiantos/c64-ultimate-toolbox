// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import MetalKit
internal import UniformTypeIdentifiers

protocol DeviceWindowControllerDelegate: AnyObject {
    func deviceWindowDidClose(_ controller: DeviceWindowController)
}

final class DeviceWindowController: NSWindowController, NSToolbarDelegate {
    weak var delegate: DeviceWindowControllerDelegate?
    let connection: C64Connection

    private let splitViewController = NSSplitViewController()
    private let centerSplitViewController = NSSplitViewController()
    private var videoViewController: VideoViewController!
    private var inspectorItem: NSSplitViewItem?
    private var debugPanelItem: NSSplitViewItem?
    private var mouseMonitor: Any?
    private var isMouseCaptured = false
    private var acceptedMouseMovedEvents = false

    init(connection: C64Connection) {
        self.connection = connection

        let defaultSize = NSRect(x: 0, y: 0, width: 1200, height: 750)
        let window = DeviceWindow(
            contentRect: defaultSize,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.minSize = NSSize(width: 700, height: 450)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = false
        window.toolbarStyle = .unified

        // Set window title
        if let info = connection.deviceInfo {
            window.title = "\(info.product) — \(info.hostname)"
        } else if connection.connectionMode == .toolbox {
            window.title = "C64 Ultimate Toolbox"
        } else {
            window.title = "C64 Ultimate Viewer"
        }

        super.init(window: window)

        setupSplitView()
        setupToolbar()

        window.contentViewController = splitViewController
        window.delegate = self

        // Frame autosave — must use NSWindowController's method, not NSWindow's
        let autosaveKey: String
        if let client = connection.apiClient {
            autosaveKey = "DeviceWindow-\(client.baseURL)"
        } else {
            autosaveKey = "DeviceWindow-Viewer-\(connection.videoPort)-\(connection.audioPort)"
        }

        if !window.setFrameUsingName(autosaveKey) {
            window.setContentSize(NSSize(width: 1200, height: 750))
            window.center()
        }

        self.windowFrameAutosaveName = autosaveKey

        videoViewController.onMenuButton = { [weak self] in
            self?.connection.machineAction(.menuButton)
        }

        connection.keyboardForwarder?.onError = { [weak self] error in
            guard let self, let window = self.window, self.connection.isConnected else { return }
            self.videoViewController.setKeyboardStripVisible(false)
            self.saveKeyboardState(enabled: false)
            self.refreshToolbarItem(.keyboard)
            let alert = NSAlert()
            alert.messageText = String(localized: "Keyboard forwarding stopped", comment: "Title after a REST keyboard request failed.")
            alert.informativeText = error.localizedDescription
            alert.beginSheetModal(for: window)
        }
        restoreKeyboardState()

        connection.joystickForwarder?.onError = { [weak self] error in
            guard let self, let window = self.window, self.connection.isConnected else { return }
            self.saveJoystickState()
            self.refreshToolbarItem(.joystick)
            let alert = NSAlert()
            if case C64APIError.inputUnavailable = error {
                alert.messageText = "Joystick Forwarding Unavailable"
                alert.informativeText = "This device's firmware cannot take joystick input over the network. On a Commodore 64 Ultimate, update to firmware 1.2 or newer."
            } else {
                alert.messageText = "Joystick forwarding stopped"
                alert.informativeText = error.localizedDescription
            }
            alert.beginSheetModal(for: window)
        }
        connection.joystickForwarder?.onControllersChanged = { [weak self] in
            self?.refreshToolbarItem(.joystick)
        }
        restoreJoystickState()

        connection.mouseForwarder?.onError = { [weak self] error in
            guard let self, let window = self.window, self.connection.isConnected else { return }
            self.setMouseForwarding(false)
            let alert = NSAlert()
            if case C64APIError.inputUnavailable = error {
                alert.messageText = "Mouse Forwarding Unavailable"
                alert.informativeText = "This device's firmware cannot take mouse input over the network. On a Commodore 64 Ultimate, update to firmware 1.2.1 or newer."
            } else {
                alert.messageText = "Mouse forwarding stopped"
                alert.informativeText = error.localizedDescription
            }
            alert.beginSheetModal(for: window)
        }
    }

    // MARK: - Keyboard Forwarding

    func handleKeyDown(with event: NSEvent) -> Bool {
        // Leave menu shortcuts to the menu bar rather than typing them on the C64.
        guard !event.modifierFlags.contains(.command) else { return false }

        // The joystick keys go to the joystick, not to the C64 keyboard.
        if connection.joystickForwarder?.handleKey(code: event.keyCode, isDown: true) == true {
            return true
        }

        guard let forwarder = connection.keyboardForwarder, forwarder.isEnabled else {
            return false
        }

        let shifted = event.modifierFlags.contains(.shift)
        let inputs: [String]
        switch event.keyCode {
        case 36, 76: inputs = shifted ? SpecialKey.shiftReturn.inputs : ["return"]
        case 51: inputs = (shifted ? SpecialKey.inst : .instDel).inputs
        case 53: inputs = SpecialKey.runStop.inputs
        case 116: inputs = ["restore"] // Page Up
        case 126: inputs = SpecialKey.cursorUp.inputs
        case 125: inputs = SpecialKey.cursorDown.inputs
        case 123: inputs = SpecialKey.cursorLeft.inputs
        case 124: inputs = SpecialKey.cursorRight.inputs
        case 115: inputs = (shifted ? SpecialKey.clr : .home).inputs
        case 122: inputs = SpecialKey.f1.inputs
        case 120: inputs = SpecialKey.f2.inputs
        case 99: inputs = SpecialKey.f3.inputs
        case 118: inputs = SpecialKey.f4.inputs
        case 96: inputs = SpecialKey.f5.inputs
        case 97: inputs = SpecialKey.f6.inputs
        case 98: inputs = SpecialKey.f7.inputs
        case 100: inputs = SpecialKey.f8.inputs
        default:
            guard let characters = event.characters, characters.count == 1,
                  let character = characters.first,
                  let mapped = C64KeyboardForwarder.inputs(for: character) else { return false }
            inputs = mapped
        }
        if event.isARepeat {
            forwarder.repeatPress(inputs)
        } else {
            forwarder.press(inputs, code: event.keyCode)
        }
        return true
    }

    func handleKeyUp(with event: NSEvent) -> Bool {
        let joystick = connection.joystickForwarder?.handleKey(code: event.keyCode, isDown: false) == true
        let keyboard = connection.keyboardForwarder?.release(code: event.keyCode) == true
        return joystick || keyboard
    }

    func windowDidResignKey(_ notification: Notification) {
        connection.keyboardForwarder?.releaseHeldKeys()
        connection.joystickForwarder?.isWindowActive = false
        releaseMouseCapture()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        connection.joystickForwarder?.isWindowActive = true
    }


    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Split View Setup

    private func setupSplitView() {
        NotificationCenter.default.addObserver(self, selector: #selector(splitViewDidResize(_:)),
                                               name: NSSplitView.didResizeSubviewsNotification,
                                               object: splitViewController.splitView)

        // Sidebar (left) — File Manager in Toolbox mode
        if connection.connectionMode == .toolbox {
            let fileManagerVC = FileManagerViewController(connection: connection)
            let sidebarItem = NSSplitViewItem(sidebarWithViewController: fileManagerVC)
            sidebarItem.minimumThickness = 300
            sidebarItem.isCollapsed = true
            splitViewController.addSplitViewItem(sidebarItem)
        }

        // Center area — vertical split: video (top) + debug panel (bottom, toggleable)
        centerSplitViewController.splitView.isVertical = false

        videoViewController = VideoViewController(connection: connection)
        let videoItem = NSSplitViewItem(viewController: videoViewController)
        videoItem.minimumThickness = 200
        centerSplitViewController.addSplitViewItem(videoItem)

        // Debug panel (bottom) — created but collapsed by default
        let debugPanel = DebugPanelViewController(connection: connection)
        debugPanel.view.setFrameSize(NSSize(width: debugPanel.view.frame.width, height: 335))
        let debugItem = NSSplitViewItem(viewController: debugPanel)
        debugItem.minimumThickness = 335
        debugItem.canCollapse = true
        debugItem.isCollapsed = true
        centerSplitViewController.addSplitViewItem(debugItem)
        debugPanelItem = debugItem

        let centerItem = NSSplitViewItem(viewController: centerSplitViewController)
        centerItem.minimumThickness = 384
        splitViewController.addSplitViewItem(centerItem)

        // Inspector (right) — persistent, starts collapsed
        let inspectorContainer = InspectorContainerViewController(connection: connection)
        let inspItem = NSSplitViewItem(inspectorWithViewController: inspectorContainer)
        inspItem.minimumThickness = 350
        inspItem.maximumThickness = 700
        inspItem.canCollapse = true
        inspItem.isCollapsed = true
        if #available(macOS 26.0, *) { inspItem.automaticallyAdjustsSafeAreaInsets = true }
        splitViewController.addSplitViewItem(inspItem)
        inspectorItem = inspItem
    }

    // MARK: - Toolbar Setup

    private func setupToolbar() {
        let toolbar = NSToolbar(identifier: "DeviceToolbar")
        toolbar.displayMode = .iconOnly
        toolbar.delegate = self
        window?.toolbar = toolbar
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        var items: [NSToolbarItem.Identifier] = []

        if connection.connectionMode == .toolbox {
            items.append(contentsOf: [
                .toggleSidebar,
                .sidebarTrackingSeparator,
                .flexibleSpace,
                .pauseResume, .resetMachine, .rebootMachine, .powerOff,
                .flexibleSpace,
                .newScratchpad, .runFile,
                .flexibleSpace,
                .keyboard, .joystick, .mouse,
                .flexibleSpace,
                .takeScreenshot, .toggleRecording,
                .flexibleSpace,
                .toggleDebugPanel,
            ])
        }

        if connection.connectionMode != .toolbox {
            items.append(contentsOf: [
                .takeScreenshot, .toggleRecording,
            ])
        }

        items.append(contentsOf: [
            .inspectorTrackingSeparator,
            .flexibleSpace,
            .toggleInspector,
        ])

        return items
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            .toggleSidebar, .sidebarTrackingSeparator,
            .newScratchpad, .runFile, .keyboard, .joystick, .mouse,
            .flexibleSpace,
            .pauseResume, .resetMachine, .rebootMachine, .powerOff,
            .toggleDebugPanel, .takeScreenshot, .toggleRecording,
            .inspectorTrackingSeparator, .toggleInspector,
        ]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch itemIdentifier {
        case .inspectorTrackingSeparator:
            let dividerIndex = splitViewController.splitViewItems.count - 2
            return NSTrackingSeparatorToolbarItem(identifier: itemIdentifier, splitView: splitViewController.splitView, dividerIndex: max(0, dividerIndex))
        case .newScratchpad:
            return makeToolbarItem(itemIdentifier, label: "New Scratchpad", icon: "square.and.pencil", action: #selector(newScratchpadTapped))
        case .runFile:
            return makeToolbarItem(itemIdentifier, label: "Run File", icon: "document.badge.arrow.up.fill", action: #selector(runFileTapped))
        case .keyboard:
            let isOn = connection.keyboardForwarder?.isEnabled == true
            return makeToolbarItem(itemIdentifier, label: "Send Keyboard", icon: isOn ? "keyboard.fill" : "keyboard", action: #selector(toggleKeyboard))
        case .joystick:
            let isOn = connection.joystickForwarder?.isEnabled == true
            let item = NSMenuToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Send Joystick"
            item.toolTip = "Send Joystick"
            item.isBordered = true
            item.showsIndicator = true
            item.image = NSImage(systemSymbolName: isOn ? "gamecontroller.fill" : "gamecontroller", accessibilityDescription: "Send Joystick")
            item.menu = makeJoystickMenu()
            return item
        case .mouse:
            let isOn = connection.mouseForwarder?.isEnabled == true
            return makeToolbarItem(itemIdentifier, label: "Send Mouse", icon: isOn ? "computermouse.fill" : "computermouse", action: #selector(toggleMouse))
        case .resetMachine:
            return makeToolbarItem(itemIdentifier, label: "Reset", icon: "arrow.counterclockwise", action: #selector(resetTapped))
        case .rebootMachine:
            return makeToolbarItem(itemIdentifier, label: "Reboot", icon: "arrow.trianglehead.2.clockwise", action: #selector(rebootTapped))
        case .powerOff:
            return makeToolbarItem(itemIdentifier, label: "Power Off", icon: "power", action: #selector(powerOffTapped))
        case .pauseResume:
            if connection.isPaused {
                return makeToolbarItem(itemIdentifier, label: "Resume", icon: "play", action: #selector(resumeMachine))
            } else {
                return makeToolbarItem(itemIdentifier, label: "Pause", icon: "pause", action: #selector(pauseMachine))
            }
        case .toggleDebugPanel:
            let isVisible = debugPanelItem?.isCollapsed == false
            return makeToolbarItem(itemIdentifier, label: "Debug", icon: isVisible ? "apple.terminal.fill" : "apple.terminal", action: #selector(toggleDebugPanel))
        case .toggleInspector:
            let isVisible = inspectorItem?.isCollapsed == false
            return makeToolbarItem(itemIdentifier, label: "Inspector", icon: isVisible ? "sidebar.trailing" : "sidebar.trailing", action: #selector(toggleInspector))
        case .takeScreenshot:
            return makeToolbarItem(itemIdentifier, label: "Screenshot", icon: "camera.fill", action: #selector(takeScreenshot))
        case .toggleRecording:
            if connection.isRecording {
                return makeToolbarItem(itemIdentifier, label: "Stop Recording", icon: "stop.circle.fill", action: #selector(toggleRecording))
            } else {
                return makeToolbarItem(itemIdentifier, label: "Record", icon: "inset.filled.rectangle.badge.record", action: #selector(toggleRecording))
            }
        default:
            return nil
        }
    }

    private func makeToolbarItem(_ identifier: NSToolbarItem.Identifier, label: String, icon: String, action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = label
        item.toolTip = label
        item.target = self
        item.action = action
        item.isBordered = true
        if let image = NSImage(systemSymbolName: icon, accessibilityDescription: label) {
            item.image = image
        }
        return item
    }

    func refreshToolbarItem(_ identifier: NSToolbarItem.Identifier) {
        guard let toolbar = window?.toolbar,
              let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == identifier }) else { return }
        toolbar.removeItem(at: index)
        toolbar.insertItem(withItemIdentifier: identifier, at: index)
    }

    // MARK: - Toolbar Actions

    @objc private func newScratchpadTapped() {
        (NSApp.delegate as? AppDelegate)?.newBASICScratchpad()
    }

    @objc private func runFileTapped() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["sid", "mod", "prg", "crt"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url,
           let data = try? Data(contentsOf: url) {
            let ext = url.pathExtension.lowercased()
            let type: RunnerType = switch ext {
            case "sid": .sid
            case "mod": .mod
            case "crt": .crt
            default: .prg
            }
            connection.runFile(type: type, data: data)
        }
    }

    @objc private func toggleKeyboard() {
        guard let forwarder = connection.keyboardForwarder else { return }
        if forwarder.isEnabled {
            forwarder.isEnabled = false
            videoViewController.setKeyboardStripVisible(false)
            saveKeyboardState(enabled: false)
        } else if UserDefaults.standard.bool(forKey: "c64_keyboard_info_shown") {
            forwarder.isEnabled = true
            videoViewController.setKeyboardStripVisible(true)
            saveKeyboardState(enabled: true)
        } else {
            let alert = NSAlert()
            alert.messageText = "Keyboard Forwarding"
            alert.informativeText = String(localized: "Keyboard forwarding sends your key presses to the C64. On firmware 1.2 or newer, keys behave like the real keyboard and work in games and the Ultimate menu. Older firmware uses the KERNAL keyboard buffer instead, which works in BASIC but not in most games.", comment: "Explanation shown when enabling C64 keyboard forwarding.")
            alert.addButton(withTitle: "Enable")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn {
                UserDefaults.standard.set(true, forKey: "c64_keyboard_info_shown")
                forwarder.isEnabled = true
                videoViewController.setKeyboardStripVisible(true)
                saveKeyboardState(enabled: true)
            }
        }
        refreshToolbarItem(.keyboard)
    }

    // MARK: - Joystick Forwarding

    private func makeJoystickMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        guard let forwarder = connection.joystickForwarder else { return menu }

        func add(_ title: String, _ action: Selector?, isOn: Bool = false, tag: Int = 0) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.tag = tag
            item.state = isOn ? .on : .off
            item.isEnabled = action != nil
            menu.addItem(item)
        }

        add("Send Joystick to C64", #selector(toggleJoystick), isOn: forwarder.isEnabled)
        menu.addItem(.separator())
        add("Control Port 1", #selector(selectJoystickPort(_:)), isOn: forwarder.port == 1, tag: 1)
        add("Control Port 2", #selector(selectJoystickPort(_:)), isOn: forwarder.port == 2, tag: 2)
        menu.addItem(.separator())
        add("Use Arrow Keys and Space", #selector(toggleJoystickKeys), isOn: forwarder.usesArrowKeys)
        menu.addItem(.separator())
        let names = forwarder.controllerNames
        if names.isEmpty {
            add("No Game Controller Connected", nil)
        } else {
            add("\(names[0]) on Port \(forwarder.port)", nil)
            if names.count > 1 {
                add("\(names[1]) on Port \(forwarder.otherPort)", nil)
            }
        }
        return menu
    }

    @objc private func toggleJoystick() {
        guard let forwarder = connection.joystickForwarder else { return }
        if !forwarder.isEnabled, connection.keyboardForwarder?.usesKernalBuffer == true {
            // The keyboard forwarder already found that this firmware has no input API.
            forwarder.onError?(C64APIError.inputUnavailable)
            return
        }
        forwarder.isEnabled.toggle()
        saveJoystickState()
        refreshToolbarItem(.joystick)
    }

    @objc private func selectJoystickPort(_ sender: NSMenuItem) {
        connection.joystickForwarder?.port = sender.tag
        saveJoystickState()
        refreshToolbarItem(.joystick)
    }

    @objc private func toggleJoystickKeys() {
        connection.joystickForwarder?.usesArrowKeys.toggle()
        saveJoystickState()
        refreshToolbarItem(.joystick)
    }

    private func joystickStateKey(_ name: String) -> String? {
        guard let client = connection.apiClient else { return nil }
        return "joystick_\(name)-\(client.baseURL)"
    }

    private func saveJoystickState() {
        guard let forwarder = connection.joystickForwarder,
              let enabledKey = joystickStateKey("enabled"),
              let portKey = joystickStateKey("port") else { return }
        let defaults = UserDefaults.standard
        defaults.set(forwarder.isEnabled, forKey: enabledKey)
        defaults.set(forwarder.port, forKey: portKey)
        defaults.set(!forwarder.usesArrowKeys, forKey: "joystick_arrow_keys_off")
    }

    private func restoreJoystickState() {
        guard let forwarder = connection.joystickForwarder,
              let enabledKey = joystickStateKey("enabled"),
              let portKey = joystickStateKey("port") else { return }
        let defaults = UserDefaults.standard
        forwarder.usesArrowKeys = !defaults.bool(forKey: "joystick_arrow_keys_off")
        if defaults.integer(forKey: portKey) == 1 { forwarder.port = 1 }
        forwarder.isWindowActive = window?.isKeyWindow == true
        forwarder.isEnabled = defaults.bool(forKey: enabledKey)
        refreshToolbarItem(.joystick)
    }

    // MARK: - Mouse Forwarding

    @objc private func toggleMouse() {
        guard let forwarder = connection.mouseForwarder else { return }
        if forwarder.isEnabled {
            setMouseForwarding(false)
        } else if connection.keyboardForwarder?.usesKernalBuffer == true {
            // The keyboard forwarder already found that this firmware has no input API.
            forwarder.onError?(C64APIError.inputUnavailable)
        } else if UserDefaults.standard.bool(forKey: "c64_mouse_info_shown") {
            setMouseForwarding(true)
        } else {
            let alert = NSAlert()
            alert.messageText = "Mouse Forwarding"
            alert.informativeText = "Your mouse becomes a Commodore 1351 mouse in control port 1. Click the picture to capture the pointer, and press Control-Option to release it."
            alert.addButton(withTitle: "Enable")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn {
                UserDefaults.standard.set(true, forKey: "c64_mouse_info_shown")
                setMouseForwarding(true)
            }
        }
    }

    private func setMouseForwarding(_ enabled: Bool) {
        if enabled {
            connection.mouseForwarder?.isEnabled = true
            if mouseMonitor == nil {
                let events: NSEvent.EventTypeMask = [
                    .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                    .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                    .otherMouseDown, .otherMouseUp, .scrollWheel, .flagsChanged,
                ]
                mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
                    guard let self else { return event }
                    return self.handleMouseEvent(event)
                }
            }
        } else {
            releaseMouseCapture()
            if let mouseMonitor {
                NSEvent.removeMonitor(mouseMonitor)
                self.mouseMonitor = nil
            }
            connection.mouseForwarder?.isEnabled = false
        }
        refreshToolbarItem(.mouse)
    }

    /// Returns nil for events that went to the C64 mouse, so the app does not act on them too.
    private func handleMouseEvent(_ event: NSEvent) -> NSEvent? {
        guard let window, let forwarder = connection.mouseForwarder else { return event }

        guard isMouseCaptured else {
            // A click on the picture captures the pointer.
            if event.type == .leftMouseDown, event.window === window, window.isKeyWindow,
               videoViewController.videoContains(windowPoint: event.locationInWindow) {
                captureMouse()
                return nil
            }
            return event
        }

        switch event.type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            // Scale so that crossing the picture on the Mac crosses the C64 screen (384 pixels wide).
            let scale = 384.0 / max(videoViewController.videoWidth, 1)
            forwarder.move(dx: event.deltaX * scale, dy: event.deltaY * scale)
        case .leftMouseDown: forwarder.setButton("left", isDown: true)
        case .leftMouseUp: forwarder.setButton("left", isDown: false)
        case .rightMouseDown: forwarder.setButton("right", isDown: true)
        case .rightMouseUp: forwarder.setButton("right", isDown: false)
        case .otherMouseDown: forwarder.setButton("middle", isDown: true)
        case .otherMouseUp: forwarder.setButton("middle", isDown: false)
        case .scrollWheel:
            // A trackpad reports many small steps; treat about 10 points as one wheel detent.
            forwarder.scroll(event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 10 : event.scrollingDeltaY)
        case .flagsChanged:
            if event.modifierFlags.isSuperset(of: [.control, .option]) { releaseMouseCapture() }
            return event
        default:
            return event
        }
        return nil
    }

    private func captureMouse() {
        guard !isMouseCaptured, let window else { return }
        isMouseCaptured = true
        acceptedMouseMovedEvents = window.acceptsMouseMovedEvents
        window.acceptsMouseMovedEvents = true
        // Freeze the Mac pointer in place and hide it; movement still arrives as deltas.
        CGAssociateMouseAndMouseCursorPosition(0)
        NSCursor.hide()
        window.subtitle = "Press ⌃⌥ to release the mouse"
    }

    private func releaseMouseCapture() {
        guard isMouseCaptured else { return }
        isMouseCaptured = false
        CGAssociateMouseAndMouseCursorPosition(1)
        NSCursor.unhide()
        window?.acceptsMouseMovedEvents = acceptedMouseMovedEvents
        window?.subtitle = ""
        connection.mouseForwarder?.releaseButtons()
    }

    private var keyboardStateKey: String? {
        guard let client = connection.apiClient else { return nil }
        return "keyboard_enabled-\(client.baseURL)"
    }

    private func saveKeyboardState(enabled: Bool) {
        guard let key = keyboardStateKey else { return }
        UserDefaults.standard.set(enabled, forKey: key)
    }

    private func restoreKeyboardState() {
        guard let key = keyboardStateKey,
              UserDefaults.standard.bool(forKey: "c64_keyboard_info_shown"),
              UserDefaults.standard.bool(forKey: key),
              let forwarder = connection.keyboardForwarder else { return }
        forwarder.isEnabled = true
        videoViewController.setKeyboardStripVisible(true)
        refreshToolbarItem(.keyboard)
    }


    @objc private func resetTapped() {
        confirmAction("Reset Machine?", "This will reset the C64.") {
            self.connection.machineAction(.reset)
        }
    }

    @objc private func rebootTapped() {
        confirmAction("Reboot Machine?", "This will reboot the C64 Ultimate.") {
            self.connection.machineAction(.reboot)
        }
    }

    @objc private func powerOffTapped() {
        confirmAction("Power Off Machine?", "This will power off the C64 Ultimate.") {
            self.connection.machineAction(.powerOff)
        }
    }

    @objc private func pauseMachine() {
        connection.machineAction(.pause) { [weak self] in
            self?.refreshToolbarItem(.pauseResume)
        }
    }

    @objc private func resumeMachine() {
        connection.machineAction(.resume) { [weak self] in
            self?.refreshToolbarItem(.pauseResume)
        }
    }

    // MARK: - Inspector Toggle

    @objc private func toggleInspector() {
        guard let inspectorItem else { return }
        inspectorItem.animator().isCollapsed.toggle()
    }

    // MARK: - Debug Panel Toggle

    @objc private func toggleDebugPanel() {
        guard let debugPanelItem else { return }
        debugPanelItem.animator().isCollapsed.toggle()

        // Set initial height when opening
        refreshToolbarItem(.toggleDebugPanel)
    }

    // MARK: - Helpers


    // MARK: - Menu Actions

    @objc func disconnectDevice() {
        window?.close()
    }

    @objc func volumeUp() {
        connection.volume = min(1.0, connection.volume + 0.1)
        connection.isMuted = false
    }

    @objc func volumeDown() {
        connection.volume = max(0.0, connection.volume - 0.1)
        connection.isMuted = false
    }

    @objc func toggleMute() {
        connection.isMuted.toggle()
        connection.audioPlayer.volume = connection.isMuted ? 0.0 : connection.volume
    }

    @objc func takeScreenshot() {
        connection.takeScreenshot()
    }

    @objc func toggleRecording() {
        connection.toggleRecording()
        refreshToolbarItem(.toggleRecording)
    }

    // MARK: - Split View Resize Tracking

    @objc private func splitViewDidResize(_ notification: Notification) {
        guard let inspectorItem else { return }
        let width = inspectorItem.viewController.view.frame.width
        if width > 0 {
            UserDefaults.standard.set(Double(width), forKey: "c64_inspector_width")
        }
    }

    // MARK: - Helpers

    private func confirmAction(_ title: String, _ message: String, action: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        guard let window else { return }
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn {
                action()
            }
        }
    }
}

// MARK: - NSWindowDelegate

extension DeviceWindowController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        setMouseForwarding(false)
        connection.disconnect()
        delegate?.deviceWindowDidClose(self)
    }

    func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions = []) -> NSApplication.PresentationOptions {
        return proposedOptions.union([.autoHideToolbar, .autoHideMenuBar, .autoHideDock])
    }
}


// MARK: - Toolbar Item Identifiers

extension NSToolbarItem.Identifier {
    static let runFile = NSToolbarItem.Identifier("runFile")
    static let keyboard = NSToolbarItem.Identifier("keyboard")
    static let joystick = NSToolbarItem.Identifier("joystick")
    static let mouse = NSToolbarItem.Identifier("mouse")
    static let resetMachine = NSToolbarItem.Identifier("resetMachine")
    static let rebootMachine = NSToolbarItem.Identifier("rebootMachine")
    static let powerOff = NSToolbarItem.Identifier("powerOff")
    static let pauseResume = NSToolbarItem.Identifier("pauseResume")
    static let toggleDebugPanel = NSToolbarItem.Identifier("toggleDebugPanel")
    static let toggleInspector = NSToolbarItem.Identifier("toggleInspector")
    static let inspectorTrackingSeparator = NSToolbarItem.Identifier("inspectorTrackingSeparator")
    static let takeScreenshot = NSToolbarItem.Identifier("takeScreenshot")
    static let toggleRecording = NSToolbarItem.Identifier("toggleRecording")
    static let newScratchpad = NSToolbarItem.Identifier("newScratchpad")
}
