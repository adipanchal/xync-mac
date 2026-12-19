import Darwin
import Foundation

/// UDP beacon every 2 s to port 52101 via local directed broadcasts
/// (PROTOCOL.md §2.1) — the fallback for networks that block mDNS, and how the phone finds the
/// Mac on its hotspot.
final class Beacon {
    static let port: UInt16 = 52101
    private var fd: Int32 = -1
    private var timer: DispatchSourceTimer?
    private let queue: DispatchQueue

    init(queue: DispatchQueue) { self.queue = queue }

    func start(deviceId: String, tcpPort: UInt16, name: String) {
        stop()
        fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
        let payload: [String: Any] = ["xync": 1, "id": deviceId, "port": Int(tcpPort), "v": protocolVersion, "name": name]
        let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 2.0)
        t.setEventHandler { [weak self] in self?.send(data) }
        t.resume()
        timer = t
    }

    func stop() {
        timer?.cancel(); timer = nil
        if fd >= 0 { close(fd); fd = -1 }
    }

    private func send(_ data: Data) {
        guard fd >= 0 else { return }
        for target in Self.broadcastTargets() {
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = Self.port.bigEndian
            addr.sin_addr = target
            _ = data.withUnsafeBytes { buf in
                withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(fd, buf.baseAddress, data.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }
    }

    /// Advertise only on active local Wi-Fi, Ethernet and sharing interfaces.
    static func broadcastTargets() -> [in_addr] {
        var out: [in_addr] = []
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return out }
        defer { freeifaddrs(ifap) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let i = p.pointee
            let flags = Int32(i.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_BROADCAST != 0, flags & IFF_LOOPBACK == 0,
                  let a = i.ifa_addr, a.pointee.sa_family == sa_family_t(AF_INET),
                  let b = i.ifa_dstaddr else { continue }
            let name = String(cString: i.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }
            let bc = b.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            if bc.s_addr != 0, !out.contains(where: { $0.s_addr == bc.s_addr }) { out.append(bc) }
        }
        return out
    }

    /// This Mac's IPv4 addresses for the QR code (§4.12): no loopback or link-local; LAN interfaces first.
    static func localIPv4() -> [String] {
        var lan: [String] = [], other: [String] = []
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return [] }
        defer { freeifaddrs(ifap) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let i = p.pointee
            let flags = Int32(i.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0,
                  let a = i.ifa_addr, a.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(a, socklen_t(a.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            let ip = String(cString: host)
            guard !ip.isEmpty, !ip.hasPrefix("169.254."), !lan.contains(ip), !other.contains(ip) else { continue }
            if flags & IFF_BROADCAST != 0 { lan.append(ip) } else { other.append(ip) }
        }
        return Array((lan + other).prefix(4))
    }

    /// "en0 192.168.1.2/24 …" — used to tell real network changes from noise.
    static func interfaceSignature() -> String {
        var parts: [String] = []
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return "" }
        defer { freeifaddrs(ifap) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let i = p.pointee
            guard Int32(i.ifa_flags) & IFF_UP != 0, Int32(i.ifa_flags) & IFF_LOOPBACK == 0,
                  let a = i.ifa_addr, a.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(a, socklen_t(a.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            parts.append("\(String(cString: i.ifa_name)) \(String(cString: host))")
        }
        return parts.sorted().joined(separator: ", ")
    }
}
