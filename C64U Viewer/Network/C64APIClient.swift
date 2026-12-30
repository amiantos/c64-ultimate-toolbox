// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

struct DeviceInfo: Codable, Sendable {
    let product: String
    let firmwareVersion: String
    let fpgaVersion: String
    let coreVersion: String?
    let hostname: String
    let uniqueId: String?

    enum CodingKeys: String, CodingKey {
        case product, hostname
        case firmwareVersion = "firmware_version"
        case fpgaVersion = "fpga_version"
        case coreVersion = "core_version"
        case uniqueId = "unique_id"
    }
}

final class C64APIClient: Sendable {
    let baseURL: String
    let password: String?

    /// Character set for encoding query parameter values — matches JS encodeURIComponent behavior.
    /// Removes /:&=+ from urlQueryAllowed so forward slashes in file paths get encoded as %2F.
    private static let queryValueAllowed: CharacterSet = {
        var cs = CharacterSet.urlQueryAllowed
        cs.remove(charactersIn: "/:&=+")
        return cs
    }()

    private static func encodeQueryValue(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) ?? value
    }

    init(host: String, password: String? = nil) {
        self.baseURL = "http://\(host)"
        self.password = password?.isEmpty == true ? nil : password
    }

    // MARK: - Device Info

    func fetchInfo() async throws -> DeviceInfo {
        try await get("/v1/info")
    }

    // MARK: - Streams

    func startStream(_ name: String, clientIP: String, port: UInt16) async throws {
        try await put("/v1/streams/\(name):start?ip=\(clientIP):\(port)")
    }

    func stopStream(_ name: String) async throws {
        try await put("/v1/streams/\(name):stop")
    }

    // MARK: - Runners

    func runSID(data: Data) async throws {
        let boundary = UUID().uuidString
        var body = Data("--\(boundary)\r\n".utf8)
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"upload.sid\"\r\n".utf8))
        body.append(Data("Content-Type: application/octet-stream\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        try await post("/v1/runners:sidplay", body: body, contentType: "multipart/form-data; boundary=\(boundary)")
    }

    func runMOD(data: Data) async throws {
        try await post("/v1/runners:modplay", body: data)
    }

    func runPRG(data: Data) async throws {
        try await post("/v1/runners:run_prg", body: data)
    }

    func runCRT(data: Data) async throws {
        try await post("/v1/runners:run_crt", body: data)
    }

    // MARK: - Runners (by device path)

    func runPRGByPath(_ path: String) async throws {
        let encoded = Self.encodeQueryValue(path)
        Log.info("runPRGByPath: '\(path)' -> '\(encoded)'")
        try await put("/v1/runners:run_prg?file=\(encoded)")
    }

    func loadPRGByPath(_ path: String) async throws {
        let encoded = Self.encodeQueryValue(path)
        Log.info("loadPRGByPath: '\(path)' -> '\(encoded)'")
        try await put("/v1/runners:load_prg?file=\(encoded)")
    }

    func playSIDByPath(_ path: String) async throws {
        let encoded = Self.encodeQueryValue(path)
        Log.info("playSIDByPath: '\(path)' -> '\(encoded)'")
        try await put("/v1/runners:sidplay?file=\(encoded)")
    }

    func playMODByPath(_ path: String) async throws {
        let encoded = Self.encodeQueryValue(path)
        Log.info("playMODByPath: '\(path)' -> '\(encoded)'")
        try await put("/v1/runners:modplay?file=\(encoded)")
    }

    func runCRTByPath(_ path: String) async throws {
        let encoded = Self.encodeQueryValue(path)
        Log.info("runCRTByPath: '\(path)' -> '\(encoded)'")
        try await put("/v1/runners:run_crt?file=\(encoded)")
    }

    // MARK: - Drives

    func fetchDrives() async throws -> [String: [String: Any]] {
        let request = makeRequest("/v1/drives", method: "GET")
        let (data, response) = try await URLSession.shared.data(for: request)
        try validateResponse(response, data: data)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let drives = json["drives"] as? [[String: Any]] else {
            return [:]
        }
        // Flatten: [ {"a": {...}}, {"b": {...}} ] → ["a": {...}, "b": {...}]
        var result: [String: [String: Any]] = [:]
        for driveObj in drives {
            for (key, value) in driveObj {
                if let info = value as? [String: Any] {
                    result[key] = info
                }
            }
        }
        return result
    }

    func mountDisk(drive: String, imagePath: String) async throws {
        let encoded = Self.encodeQueryValue(imagePath)
        Log.info("mountDisk: drive=\(drive) path='\(imagePath)' -> '\(encoded)'")
        try await put("/v1/drives/\(drive):mount?image=\(encoded)")
    }

    func removeDisk(drive: String) async throws {
        try await put("/v1/drives/\(drive):remove")
    }

    func resetDrive(_ drive: String) async throws {
        try await put("/v1/drives/\(drive):reset")
    }

    // MARK: - Disk Image Creation

    func createD64(path: String, tracks: Int = 35) async throws {
        let encoded = Self.encodeQueryValue(path)
        try await put("/v1/files/\(encoded):create_d64?tracks=\(tracks)")
    }

    func createD71(path: String) async throws {
        let encoded = Self.encodeQueryValue(path)
        try await put("/v1/files/\(encoded):create_d71")
    }

    func createD81(path: String) async throws {
        let encoded = Self.encodeQueryValue(path)
        try await put("/v1/files/\(encoded):create_d81")
    }

    func createDNP(path: String, tracks: Int) async throws {
        let encoded = Self.encodeQueryValue(path)
        try await put("/v1/files/\(encoded):create_dnp?tracks=\(tracks)")
    }

    // MARK: - Configuration

    func fetchConfigCategories() async throws -> [String] {
        let request = makeRequest("/v1/configs", method: "GET")
        let (data, response) = try await URLSession.shared.data(for: request)
        try validateResponse(response, data: data)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let categories = json["categories"] as? [String] else { return [] }
        return categories
    }

    func fetchConfigCategory(_ category: String) async throws -> [String: Any] {
        let encoded = category.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? category
        let request = makeRequest("/v1/configs/\(encoded)", method: "GET")
        let (data, response) = try await URLSession.shared.data(for: request)
        try validateResponse(response, data: data)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json[category] as? [String: Any] else { return [:] }
        return items
    }

    func setConfigItem(_ category: String, item: String, value: String) async throws {
        let catEncoded = category.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? category
        let itemEncoded = item.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? item
        let valEncoded = Self.encodeQueryValue(value)
        try await put("/v1/configs/\(catEncoded)/\(itemEncoded)?value=\(valEncoded)")
    }

    func fetchConfigItemDetails(_ category: String, item: String) async throws -> [String: Any] {
        let catEncoded = category.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? category
        let itemEncoded = item.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? item
        let request = makeRequest("/v1/configs/\(catEncoded)/\(itemEncoded)", method: "GET")
        let (data, response) = try await URLSession.shared.data(for: request)
        try validateResponse(response, data: data)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let categoryData = json[category] as? [String: Any],
              let itemData = categoryData[item] as? [String: Any] else { return [:] }
        return itemData
    }

    func saveConfigToFlash() async throws {
        try await put("/v1/configs:save_to_flash")
    }

    func loadConfigFromFlash() async throws {
        try await put("/v1/configs:load_from_flash")
    }

    func resetConfigToDefault() async throws {
        let request = makeRequest("/v1/configs:reset_to_default", method: "PUT")
        let (data, response) = try await URLSession.shared.data(for: request)
        // Device may reboot — treat 502 as success
        if let http = response as? HTTPURLResponse, http.statusCode == 502 {
            return
        }
        try validateResponse(response, data: data)
    }

    // MARK: - Machine Control

    func machineReset() async throws {
        try await put("/v1/machine:reset")
    }

    func machineReboot() async throws {
        try await put("/v1/machine:reboot")
    }

    func machinePowerOff() async throws {
        try await put("/v1/machine:poweroff")
    }

    func menuButton() async throws {
        try await put("/v1/machine:menu_button")
    }

    func machinePause() async throws {
        try await put("/v1/machine:pause")
    }

    func machineResume() async throws {
        try await put("/v1/machine:resume")
    }

    // MARK: - Memory Access

    func readMem(address: Int, length: Int = 1) async throws -> Data {
        let hex = String(format: "%04X", address)
        let request = makeRequest("/v1/machine:readmem?address=\(hex)&length=\(length)", method: "GET")
        let (data, response) = try await URLSession.shared.data(for: request)
        try validateResponse(response, data: data)
        return data
    }

    func writeMem(address: Int, data: Data) async throws {
        let hex = String(format: "%04X", address)
        try await post("/v1/machine:writemem?address=\(hex)", body: data)
    }

    func writeMemHex(address: Int, dataHex: String) async throws {
        let addrHex = String(format: "%04X", address)
        try await put("/v1/machine:writemem?address=\(addrHex)&data=\(dataHex)")
    }

    func sendKeyboardInputs(_ inputs: [String], transition: KeyboardTransition) async throws {
        try await sendInputEvents([InputEvent(inputs: inputs, transition: transition)])
    }

    enum BASICCommand {
        case loadFirstDiskProgram, run

        fileprivate var keys: [[String]] {
            switch self {
            case .loadFirstDiskProgram:
                [["l"], ["o"], ["a"], ["d"], ["left_shift", "2"], ["star"],
                 ["left_shift", "2"], ["comma"], ["8"], ["return"]]
            case .run:
                [["r"], ["u"], ["n"], ["return"]]
            }
        }

        /// The same command as PETSCII, for devices without the REST input API.
        fileprivate var petscii: [UInt8] {
            switch self {
            case .loadFirstDiskProgram: Array("LOAD\"*\",8\r".utf8)
            case .run: Array("RUN\r".utf8)
            }
        }
    }

    /// Types a BASIC command, through the REST input API where the firmware has it and
    /// through the KERNAL keyboard buffer ($0277, count in $00C6) where it does not.
    func typeCommand(_ command: BASICCommand) async throws {
        do {
            try await sendInputEvents(command.keys.map { InputEvent(inputs: $0, transition: .tap) })
        } catch C64APIError.inputUnavailable {
            let bytes = command.petscii
            try await writeMem(address: 0x0277, data: Data(bytes))
            try await writeMem(address: 0x00C6, data: Data([UInt8(bytes.count)]))
        }
    }

    struct JoystickChange {
        let port: Int
        let inputs: [String]
        let transition: KeyboardTransition
    }

    /// Presses or releases joystick inputs (`up`, `down`, `left`, `right`, `fire`, `fire2`, `fire3`) on port 1 or 2.
    func sendJoystickChanges(_ changes: [JoystickChange]) async throws {
        try await sendInputEvents(changes.map {
            InputEvent(kind: "joystick", inputs: $0.inputs, transition: $0.transition, port: $0.port)
        })
    }

    struct MouseUpdate {
        /// Relative motion in mouse counts, -127...127; positive is right and down.
        var moveX = 0
        var moveY = 0
        /// Wheel detents, -64...64; positive turns away from the user.
        var wheel = 0
        /// Buttons (`left`, `right`, `middle`) that went down or up.
        var pressed: [String] = []
        var released: [String] = []

        var isEmpty: Bool {
            moveX == 0 && moveY == 0 && wheel == 0 && pressed.isEmpty && released.isEmpty
        }
    }

    /// Sends one step of mouse input and returns how many mouse reports the device still has queued.
    /// Motion goes first, because the buttons changed after the pointer got where it is.
    @discardableResult
    func sendMouseUpdate(_ update: MouseUpdate) async throws -> Int {
        var events: [InputEvent] = []
        if update.moveX != 0 || update.moveY != 0 {
            events.append(InputEvent(kind: "mouse", move: .init(x: update.moveX == 0 ? nil : update.moveX,
                                                                 y: update.moveY == 0 ? nil : update.moveY)))
        }
        if update.wheel != 0 {
            events.append(InputEvent(kind: "mouse", wheel: .init(vertical: update.wheel)))
        }
        if !update.released.isEmpty {
            events.append(InputEvent(kind: "mouse", inputs: update.released, transition: .release))
        }
        if !update.pressed.isEmpty {
            events.append(InputEvent(kind: "mouse", inputs: update.pressed, transition: .press))
        }
        guard !events.isEmpty else { return 0 }
        return try await sendInputEvents(events)
    }

    func releaseAllInputs() async throws {
        try await sendInputEvents([InputEvent(kind: "release_all")])
    }

    private struct InputEvent: Encodable {
        var kind = "keyboard"
        var inputs: [String]?
        var transition: KeyboardTransition?
        var port: Int?
        var move: Move?
        var wheel: Wheel?

        struct Move: Encodable {
            var x: Int?
            var y: Int?
        }

        struct Wheel: Encodable {
            var vertical: Int?
        }
    }

    /// Returns the number of mouse reports the device still has queued.
    @discardableResult
    private func sendInputEvents(_ events: [InputEvent]) async throws -> Int {
        let body = try JSONEncoder().encode(["events": events])
        let data: Data
        do {
            data = try await post("/v1/machine:input", body: body, contentType: "application/json")
        } catch C64APIError.httpError(let code, _) where code == 404 || code == 501 {
            // 404: firmware older than the input API (C64U before 1.2). 501: hardware without it.
            throw C64APIError.inputUnavailable
        }
        struct Reply: Decodable {
            struct Mouse: Decodable { let pending: Int? }
            let errors: [String]
            let mouse: Mouse?
        }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        if !reply.errors.isEmpty {
            throw NSError(domain: "C64KeyboardInput", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: reply.errors.joined(separator: ", ")])
        }
        return reply.mouse?.pending ?? 0
    }

    // MARK: - HTTP Helpers

    @discardableResult
    private func get<T: Decodable>(_ path: String) async throws -> T {
        let request = makeRequest(path, method: "GET")
        let (data, response) = try await URLSession.shared.data(for: request)
        try validateResponse(response, data: data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    @discardableResult
    private func put(_ path: String) async throws -> Data {
        let request = makeRequest(path, method: "PUT")
        let (data, response) = try await URLSession.shared.data(for: request)
        try validateResponse(response, data: data)
        return data
    }

    @discardableResult
    private func post(_ path: String, body: Data, contentType: String = "application/octet-stream") async throws -> Data {
        var request = makeRequest(path, method: "POST")
        request.httpBody = body
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.data(for: request)
        try validateResponse(response, data: data)
        return data
    }

    private func makeRequest(_ path: String, method: String) -> URLRequest {
        let urlString = "\(baseURL)\(path)"
        Log.debug("[\(method)] \(urlString)")
        var request = URLRequest(url: URL(string: urlString)!)
        request.httpMethod = method
        if let password {
            request.setValue(password, forHTTPHeaderField: "X-Password")
        }
        return request
    }

    /// The text of the `errors` array the firmware sends with a refused request, if there is one.
    private static func deviceErrorMessage(in data: Data?) -> String? {
        struct Reply: Decodable { let errors: [String] }
        guard let data, let reply = try? JSONDecoder().decode(Reply.self, from: data),
              !reply.errors.isEmpty else { return nil }
        return reply.errors.joined(separator: " ")
    }

    private func validateResponse(_ response: URLResponse, data: Data? = nil) throws {
        guard let http = response as? HTTPURLResponse else {
            Log.error("Invalid response (not HTTP)")
            throw C64APIError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let body = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            Log.error("HTTP \(http.statusCode): \(http.url?.absoluteString ?? "?") — \(body)")
            throw C64APIError.httpError(http.statusCode, message: Self.deviceErrorMessage(in: data))
        }
    }
}

enum C64APIError: LocalizedError {
    case invalidResponse
    case inputUnavailable
    /// A refused request, with the reason the device gave for it when it gave one.
    case httpError(Int, message: String? = nil)

    var errorDescription: String? {
        switch self {
        case .inputUnavailable:
            String(localized: "This device does not support REST keyboard input.", comment: "Device returned HTTP 404 or 501 for keyboard input.")
        case .invalidResponse:
            "Invalid response from device"
        case .httpError(let code, let message):
            message ?? "HTTP error \(code)"
        }
    }
}
