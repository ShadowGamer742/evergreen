import Foundation
import dnssd

/// Announces Evergreen so Settings > Developer Mode can list "Pair with Evergreen".
final class Bonjour {
    private var service: DNSServiceRef?
    private let queue = DispatchQueue(label: "evergreen.bonjour")

    /// Returns a message if iOS turned the announcement down.
    func start(name: String, port: UInt16, txt: [TxtRecord]) -> String? {
        stop()
        var record = Data()
        for item in txt {
            let entry = Data("\(item.key)=\(item.value)".utf8)
            guard entry.count < 256 else { continue }
            record.append(UInt8(entry.count))
            record.append(entry)
        }
        let status: DNSServiceErrorType = record.withUnsafeBytes { bytes in
            DNSServiceRegister(&service, 0, 0, name, "_remotepairing-pairable-host._tcp", nil, nil,
                               port.bigEndian, UInt16(record.count), bytes.baseAddress, nil, nil)
        }
        guard status == 0, let service else {
            return "iOS blocked the pairing announcement (\(status)). Allow Local Network for Evergreen in Settings, then try again."
        }
        DNSServiceSetDispatchQueue(service, queue)
        return nil
    }

    func stop() {
        if let service { DNSServiceRefDeallocate(service) }
        service = nil
    }

    deinit { stop() }
}
