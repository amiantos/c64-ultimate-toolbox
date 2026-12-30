// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

enum KeyboardTransition: String, Encodable {
    case press, release, tap
}

/// Forwards Mac key events to the C64.
///
/// Firmware with the REST input API (C64U 1.2+, U64 3.15+) gets real key presses and
/// releases at CIA level. Older firmware answers 404/501 for that endpoint; the forwarder
/// then switches to writing PETSCII into the KERNAL keyboard buffer for the rest of the
/// connection, which works in BASIC but not in programs that scan the keyboard themselves.
@MainActor
final class C64KeyboardForwarder {
    var isEnabled = false {
        didSet {
            if isEnabled {
                recoverIfNeeded()
            } else {
                releaseHeldKeys()
            }
        }
    }

    var onError: ((Error) -> Void)?

    /// True once the device has refused the REST input API and keys go through the KERNAL buffer.
    private(set) var usesKernalBuffer = false

    private struct PendingEvent {
        /// Every key of the chord, used to pick the PETSCII code in KERNAL buffer mode.
        let chord: [String]
        /// The keys whose state actually changes, sent to the REST input API.
        let changed: [String]
        let transition: KeyboardTransition
    }

    private var recoveryKey: String { "keyboardRecovery-" + client.baseURL }
    private let client: C64APIClient
    private var held: [UInt16: [String]] = [:]
    private var queue: [PendingEvent] = []
    private var isSending = false

    // KERNAL keyboard buffer: $0277-$0280 (10 bytes), with the count in $00C6.
    private static let kernalBufferAddress = 0x0277
    private static let kernalCountAddress = 0x00C6
    private static let kernalBufferSize = 10

    init(client: C64APIClient) {
        self.client = client
        recoverIfNeeded()
    }

    func press(_ inputs: [String], code: UInt16) {
        guard isEnabled, held[code] == nil else { return }
        // RESTORE is wired to NMI, not the key matrix: the firmware rejects press and release
        // for it and accepts only a tap, so there is nothing to let go of on key up.
        if inputs.contains("restore") {
            held[code] = []
            enqueue(inputs, changed: inputs, .tap)
            return
        }
        let active = Set(held.values.joined())
        held[code] = inputs
        enqueue(inputs, changed: inputs.filter { !active.contains($0) }, .press)
    }

    /// A key repeat from macOS. The C64 repeats held keys itself, so this only matters
    /// in KERNAL buffer mode, where nothing is actually held down.
    func repeatPress(_ inputs: [String]) {
        guard isEnabled, usesKernalBuffer else { return }
        enqueue(inputs, changed: [], .tap)
    }

    @discardableResult
    func release(code: UInt16) -> Bool {
        guard let inputs = held.removeValue(forKey: code) else { return false }
        let active = Set(held.values.joined())
        enqueue(inputs, changed: inputs.reversed().filter { !active.contains($0) }, .release)
        return true
    }

    func releaseHeldKeys() {
        for code in Array(held.keys) { release(code: code) }
    }

    func tap(_ key: SpecialKey) {
        guard isEnabled else { return }
        let active = Set(held.values.joined())
        enqueue(key.inputs, changed: key.inputs.filter { !active.contains($0) }, .tap)
    }

    private func enqueue(_ chord: [String], changed: [String], _ transition: KeyboardTransition) {
        guard !chord.isEmpty else { return }
        queue.append(PendingEvent(chord: chord, changed: changed, transition: transition))
        startSending()
    }

    private func recoverIfNeeded() {
        if UserDefaults.standard.bool(forKey: recoveryKey) { startSending() }
    }

    private func startSending() {
        guard !isSending else { return }
        isSending = true
        Task {
            do {
                if UserDefaults.standard.bool(forKey: recoveryKey) {
                    do {
                        try await client.releaseAllInputs()
                    } catch C64APIError.inputUnavailable {
                        switchToKernalBuffer()
                    }
                    UserDefaults.standard.removeObject(forKey: recoveryKey)
                }
                while !queue.isEmpty {
                    let event = queue.removeFirst()
                    if !usesKernalBuffer {
                        guard !event.changed.isEmpty else { continue }
                        do {
                            try await client.sendKeyboardInputs(event.changed, transition: event.transition)
                            continue
                        } catch C64APIError.inputUnavailable {
                            switchToKernalBuffer()
                        }
                    }
                    if event.transition != .release, let petscii = Self.petscii(for: event.chord) {
                        try await writeToKernalBuffer(petscii)
                    }
                }
            } catch {
                // A failed REST request may have left keys held down on the C64; release them next time.
                if !usesKernalBuffer {
                    UserDefaults.standard.set(true, forKey: recoveryKey)
                }
                held.removeAll()
                queue.removeAll()
                isEnabled = false
                Log.error("Keyboard input failed: \(error.localizedDescription)")
                onError?(error)
            }
            isSending = false
        }
    }

    // MARK: - KERNAL Buffer Fallback

    private func switchToKernalBuffer() {
        guard !usesKernalBuffer else { return }
        usesKernalBuffer = true
        Log.info("Device has no REST input API; forwarding keys through the KERNAL keyboard buffer")
    }

    private func writeToKernalBuffer(_ petscii: UInt8) async throws {
        // Wait up to two seconds for the C64 to make room, then drop the key.
        for _ in 0..<40 {
            let counter = try await client.readMem(address: Self.kernalCountAddress, length: 1)
            guard let count = counter.first.map(Int.init) else { return }
            if count < Self.kernalBufferSize {
                try await client.writeMemHex(address: Self.kernalBufferAddress + count,
                                             dataHex: String(format: "%02X", petscii))
                try await client.writeMemHex(address: Self.kernalCountAddress,
                                             dataHex: String(format: "%02X", count + 1))
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// The PETSCII code a chord of REST input names would type, for KERNAL buffer mode.
    static func petscii(for inputs: [String]) -> UInt8? {
        let shifted = inputs.contains("left_shift") || inputs.contains("right_shift")
        let keys = inputs.filter { $0 != "left_shift" && $0 != "right_shift" }
        guard keys.count == 1, let key = keys.first else { return nil }
        if key.count == 1, let ascii = key.first?.asciiValue {
            switch ascii {
            case 97...122: return ascii - 97 + (shifted ? 0xC1 : 0x41)
            case 49...57: return shifted ? ascii - 0x10 : ascii
            case 48: return ascii
            default: break
            }
        }
        return (shifted ? shiftedPetscii : plainPetscii)[key]
    }

    private static let plainPetscii: [String: UInt8] = [
        "space": 0x20, "plus": 0x2B, "minus": 0x2D, "period": 0x2E, "colon": 0x3A,
        "at": 0x40, "comma": 0x2C, "pound": 0x5C, "star": 0x2A, "semicolon": 0x3B,
        "equals": 0x3D, "arrow_up": 0x5E, "arrow_left": 0x5F, "slash": 0x2F,
        "return": 0x0D, "run_stop": 0x03, "clr_home": 0x13, "inst_del": 0x14,
        "f1": 0x85, "f3": 0x86, "f5": 0x87, "f7": 0x88,
        "cursor_up_down": 0x11, "cursor_left_right": 0x1D
    ]

    private static let shiftedPetscii: [String: UInt8] = [
        "space": 0x20, "colon": 0x5B, "semicolon": 0x5D, "comma": 0x3C, "period": 0x3E,
        "slash": 0x3F, "return": 0x8D, "clr_home": 0x93, "inst_del": 0x94,
        "f1": 0x89, "f3": 0x8A, "f5": 0x8B, "f7": 0x8C,
        "cursor_up_down": 0x91, "cursor_left_right": 0x9D
    ]

    // MARK: - Character Mapping

    static func inputs(for character: Character) -> [String]? {
        if let ascii = character.asciiValue {
            switch ascii {
            case 65...90: return ["left_shift", character.lowercased()]
            case 97...122, 48...57: return [String(character)]
            default: break
            }
        }
        if let key = symbols[character] { return [key] }
        if let key = shiftedSymbols[character] { return ["left_shift", key] }
        return nil
    }

    private static let symbols: [Character: String] = [
        " ": "space", "+": "plus", "-": "minus", ".": "period", ":": "colon",
        "@": "at", ",": "comma", "£": "pound", "*": "star", ";": "semicolon",
        "=": "equals", "↑": "arrow_up", "←": "arrow_left", "/": "slash"
    ]

    private static let shiftedSymbols: [Character: String] = [
        "!": "1", "\"": "2", "#": "3", "$": "4", "%": "5", "&": "6",
        "'": "7", "(": "8", ")": "9", "[": "colon", "]": "semicolon",
        "<": "comma", ">": "period", "?": "slash"
    ]
}

// MARK: - Special Keys

enum SpecialKey: String, CaseIterable, Identifiable {
    case runStop = "RUN/STOP"
    case stopRestore = "RUN/STOP + RESTORE"
    case home = "HOME"
    case clr = "CLR"
    case instDel = "DEL"
    case inst = "INST"
    case f1 = "F1"
    case f2 = "F2"
    case f3 = "F3"
    case f4 = "F4"
    case f5 = "F5"
    case f6 = "F6"
    case f7 = "F7"
    case f8 = "F8"
    case cursorUp = "▲"
    case cursorDown = "▼"
    case cursorLeft = "◀"
    case cursorRight = "▶"
    case pound = "£"
    case upArrow = "↑"
    case leftArrow = "←"
    case shiftReturn = "SH+RET"

    var id: String { rawValue }

    var inputs: [String] {
        switch self {
        case .runStop: ["run_stop"]
        case .stopRestore: ["run_stop", "restore"]
        case .home: ["clr_home"]
        case .clr: ["left_shift", "clr_home"]
        case .instDel: ["inst_del"]
        case .inst: ["left_shift", "inst_del"]
        case .f1: ["f1"]
        case .f2: ["left_shift", "f1"]
        case .f3: ["f3"]
        case .f4: ["left_shift", "f3"]
        case .f5: ["f5"]
        case .f6: ["left_shift", "f5"]
        case .f7: ["f7"]
        case .f8: ["left_shift", "f7"]
        case .cursorUp: ["left_shift", "cursor_up_down"]
        case .cursorDown: ["cursor_up_down"]
        case .cursorLeft: ["left_shift", "cursor_left_right"]
        case .cursorRight: ["cursor_left_right"]
        case .pound: ["pound"]
        case .upArrow: ["arrow_up"]
        case .leftArrow: ["arrow_left"]
        case .shiftReturn: ["left_shift", "return"]
        }
    }
}
