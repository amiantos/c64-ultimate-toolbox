// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import GameController

/// Drives the C64's joystick ports from the Mac keyboard and from game controllers.
///
/// The arrow keys and Space, and the first connected controller, both drive the selected
/// port and can be used at the same time. A second controller drives the other port.
/// Needs the REST input API (C64U firmware 1.2+, U64 firmware 3.15+); there is no
/// fallback for older firmware, because a joystick cannot be faked through the KERNAL.
@MainActor
final class C64JoystickForwarder {
    var isEnabled = false {
        didSet {
            guard isEnabled != oldValue else { return }
            if isEnabled {
                attachControllers()
            } else {
                keyInputs.removeAll()
                controllerInputs.removeAll()
                sync()
            }
        }
    }

    /// The control port (1 or 2) driven by the keyboard and the first controller.
    var port = 2 {
        didSet { if port != oldValue { sync() } }
    }

    /// Whether the arrow keys and Space act as a joystick while forwarding is on.
    var usesArrowKeys = true {
        didSet {
            guard usesArrowKeys != oldValue else { return }
            keyInputs.removeAll()
            sync()
        }
    }

    /// Only the key window drives the joystick: everything is released when it loses focus,
    /// and the controllers are read again when it gets focus back.
    var isWindowActive = false {
        didSet {
            guard isWindowActive != oldValue else { return }
            if isWindowActive {
                attachControllers()
            } else {
                keyInputs.removeAll()
                controllerInputs.removeAll()
                sync()
            }
        }
    }

    var onError: ((Error) -> Void)?
    var onControllersChanged: (() -> Void)?

    /// Names of the controllers in use: the first drives `port`, the second the other port.
    var controllerNames: [String] {
        controllers.map { $0.vendorName ?? "Game Controller" }
    }

    var otherPort: Int { port == 1 ? 2 : 1 }

    private let client: C64APIClient
    private var controllers: [GCController] = []
    private var keyInputs: Set<String> = []
    private var controllerInputs: [Set<String>] = []
    private var sent: [Int: Set<String>] = [1: [], 2: []]
    private var isSending = false
    private var observers: [NSObjectProtocol] = []

    private static let stickThreshold: Float = 0.5
    private static let keyMap: [UInt16: String] = [
        126: "up", 125: "down", 123: "left", 124: "right", 49: "fire",
    ]

    init(client: C64APIClient) {
        self.client = client
        let center = NotificationCenter.default
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.attachControllers() }
            })
        }
        controllers = Self.connectedControllers()
    }

    /// Stops listening for controllers. Call before dropping the forwarder.
    func invalidate() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        if isWindowActive {
            controllers.forEach { $0.extendedGamepad?.valueChangedHandler = nil }
        }
        controllers.removeAll()
    }

    // MARK: - Keyboard

    /// Returns true when the key is one of the joystick keys and was taken.
    func handleKey(code: UInt16, isDown: Bool) -> Bool {
        guard isEnabled, usesArrowKeys, let input = Self.keyMap[code] else { return false }
        if isDown {
            keyInputs.insert(input)
        } else {
            keyInputs.remove(input)
        }
        sync()
        return true
    }

    // MARK: - Game Controllers

    private static func connectedControllers() -> [GCController] {
        Array(GCController.controllers().filter { $0.extendedGamepad != nil }.prefix(2))
    }

    /// A gamepad has a single change handler, so the forwarder of the key window claims it.
    private func attachControllers() {
        let previous = controllerNames
        controllers = Self.connectedControllers()
        if isEnabled, isWindowActive {
            for controller in controllers {
                controller.extendedGamepad?.valueChangedHandler = { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.readControllers() }
                }
            }
        }
        readControllers()
        if controllerNames != previous { onControllersChanged?() }
    }

    private func readControllers() {
        if isEnabled, isWindowActive {
            controllerInputs = controllers.map { Self.inputs(from: $0.extendedGamepad) }
        } else {
            controllerInputs.removeAll()
        }
        sync()
    }

    private static func inputs(from gamepad: GCExtendedGamepad?) -> Set<String> {
        guard let gamepad else { return [] }
        var inputs: Set<String> = []
        let x = gamepad.leftThumbstick.xAxis.value
        let y = gamepad.leftThumbstick.yAxis.value
        if gamepad.dpad.up.isPressed || y > stickThreshold { inputs.insert("up") }
        if gamepad.dpad.down.isPressed || y < -stickThreshold { inputs.insert("down") }
        if gamepad.dpad.left.isPressed || x < -stickThreshold { inputs.insert("left") }
        if gamepad.dpad.right.isPressed || x > stickThreshold { inputs.insert("right") }
        if gamepad.buttonA.isPressed || gamepad.buttonX.isPressed { inputs.insert("fire") }
        if gamepad.buttonB.isPressed { inputs.insert("fire2") }
        if gamepad.buttonY.isPressed { inputs.insert("fire3") }
        return inputs
    }

    /// The C64 dropped what this API was holding (a `release_all` from elsewhere); send it again.
    func resendState() {
        sent = [1: [], 2: []]
        sync()
    }

    // MARK: - Sending

    /// What each port should be holding right now.
    private var desired: [Int: Set<String>] {
        var state: [Int: Set<String>] = [1: [], 2: []]
        guard isEnabled, isWindowActive else { return state }
        state[port] = keyInputs.union(controllerInputs.first ?? [])
        if controllerInputs.count > 1 {
            state[otherPort] = controllerInputs[1]
        }
        return state
    }

    /// Sends the difference between what the C64 holds and what it should hold. Changes that
    /// arrive while a request is in flight are folded into the next one.
    private func sync() {
        guard !isSending else { return }
        isSending = true
        Task {
            do {
                while true {
                    let target = desired
                    var changes: [C64APIClient.JoystickChange] = []
                    for port in [1, 2] {
                        let held = sent[port] ?? []
                        let wanted = target[port] ?? []
                        let released = held.subtracting(wanted)
                        let pressed = wanted.subtracting(held)
                        if !released.isEmpty {
                            changes.append(.init(port: port, inputs: released.sorted(), transition: .release))
                        }
                        if !pressed.isEmpty {
                            changes.append(.init(port: port, inputs: pressed.sorted(), transition: .press))
                        }
                    }
                    if changes.isEmpty { break }
                    try await client.sendJoystickChanges(changes)
                    sent = target
                }
            } catch {
                // The C64 may be left holding something; let go of everything this API holds.
                if case C64APIError.inputUnavailable = error {} else {
                    try? await client.releaseAllInputs()
                }
                sent = [1: [], 2: []]
                keyInputs.removeAll()
                controllerInputs.removeAll()
                isSending = false
                isEnabled = false
                Log.error("Joystick input failed: \(error.localizedDescription)")
                onError?(error)
                return
            }
            isSending = false
        }
    }
}
