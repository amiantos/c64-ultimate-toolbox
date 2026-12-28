// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

enum KeyboardTransition: String, Encodable {
    case press, release, tap
}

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

    private var recoveryKey: String { "keyboardRecovery-" + client.baseURL }
    private let client: C64APIClient
    private var held: [UInt16: [String]] = [:]
    private var queue: [(inputs: [String], transition: KeyboardTransition)] = []
    private var isSending = false

    init(client: C64APIClient) {
        self.client = client
        recoverIfNeeded()
    }

    func press(_ inputs: [String], code: UInt16) {
        guard isEnabled, held[code] == nil else { return }
        let active = Set(held.values.joined())
        held[code] = inputs
        enqueue(inputs.filter { !active.contains($0) }, .press)
    }

    @discardableResult
    func release(code: UInt16) -> Bool {
        guard let inputs = held.removeValue(forKey: code) else { return false }
        let active = Set(held.values.joined())
        enqueue(inputs.reversed().filter { !active.contains($0) }, .release)
        return true
    }

    func releaseHeldKeys() {
        for code in Array(held.keys) { release(code: code) }
    }

    func tap(_ key: SpecialKey) {
        guard isEnabled else { return }
        let active = Set(held.values.joined())
        enqueue(key.inputs.filter { !active.contains($0) }, .tap)
    }

    private func enqueue(_ inputs: [String], _ transition: KeyboardTransition) {
        guard !inputs.isEmpty else { return }
        queue.append((inputs, transition))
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
                    try await client.releaseAllInputs()
                    UserDefaults.standard.removeObject(forKey: recoveryKey)
                }
                while !queue.isEmpty {
                    let event = queue.removeFirst()
                    try await client.sendKeyboardInputs(event.inputs, transition: event.transition)
                }
            } catch {
                if case C64APIError.inputUnavailable = error {
                    UserDefaults.standard.removeObject(forKey: recoveryKey)
                } else {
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
