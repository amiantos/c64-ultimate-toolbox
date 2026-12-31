// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreWLAN
import Foundation

/// Returns the IPv4 address this Mac uses to reach `host`, which is the address the device has to
/// send its streams to. Asks the system's routing table by connecting a UDP socket (nothing is
/// sent), so it is right with several interfaces up, such as Wi-Fi plus a VPN.
func getLocalIPAddress(reaching host: String) -> String? {
    var remote = sockaddr_in()
    remote.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    remote.sin_family = sa_family_t(AF_INET)
    remote.sin_port = in_port_t(9).bigEndian
    guard inet_pton(AF_INET, host, &remote.sin_addr) == 1 else { return getLocalIPAddress() }

    let fd = socket(AF_INET, SOCK_DGRAM, 0)
    guard fd >= 0 else { return getLocalIPAddress() }
    defer { close(fd) }

    let connected = withUnsafePointer(to: &remote) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    guard connected == 0 else { return getLocalIPAddress() }

    var local = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let named = withUnsafeMutablePointer(to: &local) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
    }
    var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
    guard named == 0, local.sin_addr.s_addr != 0,
          inet_ntop(AF_INET, &local.sin_addr, &buffer, socklen_t(buffer.count)) != nil else {
        return getLocalIPAddress()
    }
    return String(cString: buffer)
}

/// Returns the local IPv4 address when there is no device to route to yet, preferring wired
/// (non-WiFi) interfaces. VPN tunnels are skipped: the device cannot reach an address on one.
func getLocalIPAddress() -> String? {
    let wifiInterface = CWWiFiClient.shared().interface()?.interfaceName

    var candidates: [(address: String, interface: String)] = []
    var ifaddr: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
    defer { freeifaddrs(ifaddr) }

    for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
        let flags = Int32(ptr.pointee.ifa_flags)
        let addr = ptr.pointee.ifa_addr.pointee
        let name = String(cString: ptr.pointee.ifa_name)

        guard (flags & (IFF_UP | IFF_RUNNING)) != 0,
              (flags & IFF_LOOPBACK) == 0,
              (flags & IFF_POINTOPOINT) == 0,
              addr.sa_family == UInt8(AF_INET) else { continue }

        var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        if getnameinfo(ptr.pointee.ifa_addr, socklen_t(addr.sa_len),
                       &hostname, socklen_t(hostname.count),
                       nil, 0, NI_NUMERICHOST) == 0 {
            candidates.append((String(cString: hostname), name))
        }
    }

    // Prefer wired (non-WiFi) interfaces for lower latency
    if let wired = candidates.first(where: { $0.interface != wifiInterface }) {
        return wired.address
    }
    return candidates.first?.address
}
