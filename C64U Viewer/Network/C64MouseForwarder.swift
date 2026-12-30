// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Drives the C64 mouse (a 1351 on control port 1) from the Mac's mouse.
///
/// Needs the mouse events of the REST input API (C64U firmware 1.2.1+). The firmware sends
/// mouse reports at least 20ms apart and queues the rest, so motion is accumulated here and
/// sent as one report per request; whatever arrives while a request is in flight goes into
/// the next one.
@MainActor
final class C64MouseForwarder {
    var isEnabled = false {
        didSet {
            guard isEnabled != oldValue else { return }
            if !isEnabled { detach() }
        }
    }

    var onError: ((Error) -> Void)?

    private let client: C64APIClient
    private var pendingX = 0.0
    private var pendingY = 0.0
    private var pendingWheel = 0.0
    private var buttons: Set<String> = []
    private var sentButtons: Set<String> = []
    private var isSending = false
    private var hasSentAnything = false

    // Limits of one mouse report and one wheel event in the REST input API.
    private static let maxMove = 127.0
    private static let maxWheel = 64.0
    /// Above this many queued reports on the device, wait for it to catch up.
    private static let maxQueuedReports = 6

    init(client: C64APIClient) {
        self.client = client
    }

    /// Relative motion in C64 mouse counts; positive is right and down.
    func move(dx: Double, dy: Double) {
        guard isEnabled else { return }
        pendingX += dx
        pendingY += dy
        sync()
    }

    /// `button` is `left`, `right` or `middle`.
    func setButton(_ button: String, isDown: Bool) {
        guard isEnabled else { return }
        if isDown {
            buttons.insert(button)
        } else {
            buttons.remove(button)
        }
        sync()
    }

    /// Wheel movement in detents; positive turns away from the user.
    func scroll(_ detents: Double) {
        guard isEnabled else { return }
        pendingWheel += detents
        sync()
    }

    func releaseButtons() {
        guard !buttons.isEmpty else { return }
        buttons.removeAll()
        sync()
    }

    // MARK: - Sending

    private func sync() {
        guard !isSending else { return }
        isSending = true
        Task {
            do {
                while isEnabled {
                    var update = C64APIClient.MouseUpdate()
                    update.moveX = Int(max(-Self.maxMove, min(Self.maxMove, pendingX)).rounded(.towardZero))
                    update.moveY = Int(max(-Self.maxMove, min(Self.maxMove, pendingY)).rounded(.towardZero))
                    update.wheel = Int(max(-Self.maxWheel, min(Self.maxWheel, pendingWheel)).rounded(.towardZero))
                    let target = buttons
                    update.released = sentButtons.subtracting(target).sorted()
                    update.pressed = target.subtracting(sentButtons).sorted()
                    if update.isEmpty { break }

                    pendingX -= Double(update.moveX)
                    pendingY -= Double(update.moveY)
                    pendingWheel -= Double(update.wheel)

                    do {
                        let queued = try await client.sendMouseUpdate(update)
                        sentButtons = target
                        hasSentAnything = true
                        if queued > Self.maxQueuedReports {
                            try await Task.sleep(for: .milliseconds(20 * (queued - Self.maxQueuedReports)))
                        }
                    } catch C64APIError.httpError(429, _) {
                        // The device's report queue is full: drop this motion and let it drain.
                        try await Task.sleep(for: .milliseconds(200))
                    }
                }
            } catch {
                clearPending()
                isSending = false
                isEnabled = false
                Log.error("Mouse input failed: \(error.localizedDescription)")
                onError?(error)
                return
            }
            isSending = false
        }
    }

    private func clearPending() {
        pendingX = 0
        pendingY = 0
        pendingWheel = 0
        buttons.removeAll()
        sentButtons.removeAll()
    }

    /// Lets go of the buttons and unplugs the API's mouse from the C64.
    private func detach() {
        clearPending()
        guard hasSentAnything else { return }
        hasSentAnything = false
        Task {
            // `release_all` is the only request that detaches the mouse. It also drops any key or
            // joystick input the API holds, so `onDetach` lets the other forwarders send theirs again.
            try? await client.releaseAllInputs()
            onDetach?()
        }
    }

    var onDetach: (() -> Void)?
}
