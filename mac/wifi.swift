// Wi-Fi: the first time a ReglowPad iPad is plugged in, the Mac hands it a random key through the cable. From then on
// the iPad is found with Bonjour, under its random id, and both prove they hold that key (shared/channel.c).
import Foundation

let bonjourType = "_reglowpad._tcp."

/// The keys shared with the iPads, in a file only this user can read, as ssh does with its own.
enum Pairs {
    private struct Stored: Codable {
        var mac: Data
        var ipads: [String: Data] = [:]
    }
    private static let lock = NSLock()
    private static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ReglowPad/pairs.plist")
    private static var stored: Stored = {
        if let data = try? Data(contentsOf: file), let stored = try? PropertyListDecoder().decode(Stored.self, from: data),
           stored.mac.count == Int(CHANNEL_ID_SIZE), stored.ipads.values.allSatisfy({ $0.count == Int(CHANNEL_KEY_SIZE) }) {
            return stored
        }
        return Stored(mac: random(CHANNEL_ID_SIZE))
    }()

    private static func random(_ count: Int32) -> Data {
        var data = Data(count: Int(count))
        data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        return data
    }

    static var mac: Data { lock.withLock { stored.mac } }
    static var isEmpty: Bool { lock.withLock { stored.ipads.isEmpty } }
    static func key(for ipad: String) -> Data? { lock.withLock { stored.ipads[ipad] } }

    /// The key to give this iPad, over USB only: the one it had, or a new one.
    static func pair(_ ipad: String) -> Data {
        lock.withLock {
            if let key = stored.ipads[ipad] { return key }
            let key = random(CHANNEL_KEY_SIZE)
            stored.ipads[ipad] = key
            save()
            return key
        }
    }

    static func forgetAll() {
        lock.withLock {
            stored.ipads = [:]
            save()
        }
    }

    private static func save() {
        do {
            let files = FileManager.default
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
            let new = file.appendingPathExtension("new")
            guard files.createFile(atPath: new.path, contents: try PropertyListEncoder().encode(stored),
                                   attributes: [.posixPermissions: 0o600]),
                  rename(new.path, file.path) == 0 else { throw Failure("can't write \(file.path)") }
        } catch {
            print("\(Date()) pairing not saved: \(error)")  // Wi-Fi still works until the app quits
        }
    }
}

/// Where the paired iPads are on the network. Main thread, but for `iPads`.
final class Finder: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    private var browser: NetServiceBrowser?
    private var services: [String: NetService] = [:]
    private let lock = NSLock()
    private var addresses: [String: Data] = [:]

    /// Any thread: the paired iPads in reach, with their address.
    var iPads: [(id: String, address: Data)] { lock.withLock { addresses.map { ($0.key, $0.value) } } }

    /// Looks for iPads only once there is one to look for: macOS then asks for access to the local network.
    func refresh() {
        let wanted = wifiEnabled && !Pairs.isEmpty
        if wanted, browser == nil {
            browser = NetServiceBrowser()
            browser?.delegate = self
            browser?.searchForServices(ofType: bonjourType, inDomain: "local.")
        } else if !wanted, browser != nil {
            browser?.stop()
            browser = nil
            services = [:]
            lock.withLock { addresses = [:] }
        }
    }

    /// Any thread: a connection failed, the address may be an old one.
    func lookAgain(_ id: String) {
        DispatchQueue.main.async {
            self.services[id]?.stop()
            self.services[id]?.resolve(withTimeout: 5)
        }
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard Pairs.key(for: service.name) != nil else { return }
        services[service.name] = service
        service.delegate = self
        service.resolve(withTimeout: 5)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        services[service.name] = nil
        lock.withLock { addresses[service.name] = nil }
    }

    func netServiceDidResolveAddress(_ service: NetService) {
        let ipv4 = service.addresses?.first { $0.count >= 2 && $0[$0.startIndex + 1] == UInt8(AF_INET) }  // all the iPad listens on
        lock.withLock { addresses[service.name] = ipv4 }
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch error: [String: NSNumber]) {
        print("\(Date()) Bonjour search failed: \(error)")
        self.browser = nil  // `refresh` starts another one
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.refresh() }
    }
}

/// A TCP connection that gives up after 3 seconds, reads included until `setTimeout(fd, 0)`.
func connectTCP(to address: Data) throws -> Int32 {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw Failure("no socket") }
    var one: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
    let flags = fcntl(fd, F_GETFL)
    _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
    var status = address.withUnsafeBytes {
        Darwin.connect(fd, $0.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t($0.count)) == 0 ? 0 : errno
    }
    if status == EINPROGRESS {
        var waiting = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        var size = socklen_t(MemoryLayout<Int32>.size)
        status = ETIMEDOUT
        if poll(&waiting, 1, 3000) == 1 { getsockopt(fd, SOL_SOCKET, SO_ERROR, &status, &size) }
    }
    guard status == 0 else {
        close(fd)
        throw Failure(tr("iPad found on Wi-Fi, but unreachable: \(String(cString: strerror(status)))",
                         "iPad trouvé en Wi-Fi, mais injoignable : \(String(cString: strerror(status)))"))
    }
    _ = fcntl(fd, F_SETFL, flags)
    setTimeout(fd, 3)
    return fd
}

func setTimeout(_ fd: Int32, _ seconds: Int) {
    var time = timeval(tv_sec: seconds, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
}
