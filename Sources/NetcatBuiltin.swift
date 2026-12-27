import Darwin
import Foundation

/// POSIX-socket implementation of `nc` (netcat) for the embedded shell.
///
/// Replaces `network_ios`'s `netcat` when invoked without pipes/redirects because
/// the vendored `netcat.c` calls blocking `connect()` without respecting `-w` and
/// leaks `error = %d %d` debug lines to stdout on connect failure.
enum NetcatBuiltin {
    struct Options {
        var zeroIO = false          // -z
        var verbose = false         // -v
        var udp = false             // -u
        var numeric = false         // -n
        var ipv4Only = false        // -4
        var ipv6Only = false        // -6
        var listen = false          // -l
        var keepListening = false   // -k
        var shutdownOnEOF = false   // -N
        var idleTimeoutSec: Int?    // -w (also caps connect if -G is absent)
        var connectTimeoutSec: Int? // -G
        var quitAfterEOFSec: Int?   // -q
        var sourcePort: String?     // -p
        var sourceAddr: String?     // -s
        var help = false            // -h
        var positionals: [String] = []
    }

    static let usage = """
        usage: nc [-46hklnuvzN] [-G conntimo] [-p source_port] [-q secs]
                  [-s source_ip_address] [-w timeout] [destination] [port]
        """

    struct ParseError: Error {
        let message: String
    }

    static func parse(_ argv: [String]) -> Result<Options, ParseError> {
        var opts = Options()
        var i = 1
        var endOfFlags = false
        while i < argv.count {
            let arg = argv[i]
            i += 1
            if endOfFlags || !arg.hasPrefix("-") || arg == "-" {
                opts.positionals.append(arg)
                continue
            }
            if arg == "--" {
                endOfFlags = true
                continue
            }
            let chars = Array(arg.dropFirst())
            var j = 0
            while j < chars.count {
                let c = chars[j]
                j += 1
                func takeValue(_ flag: Character) -> String? {
                    if j < chars.count {
                        let rest = String(chars[j...])
                        j = chars.count
                        return rest
                    }
                    guard i < argv.count else { return nil }
                    let v = argv[i]
                    i += 1
                    return v
                }
                func parseNonNegativeInt(_ raw: String, flag: Character) -> Result<Int, ParseError> {
                    guard let val = Int(raw), val >= 0, val < (Int32.max / 1000) else {
                        return .failure(ParseError(message: "nc: invalid -\(flag) timeout: \(raw)\n"))
                    }
                    return .success(val)
                }
                switch c {
                case "4": opts.ipv4Only = true
                case "6": opts.ipv6Only = true
                case "h": opts.help = true
                case "k": opts.keepListening = true
                case "l": opts.listen = true
                case "n": opts.numeric = true
                case "N": opts.shutdownOnEOF = true
                case "u": opts.udp = true
                case "v": opts.verbose = true
                case "z": opts.zeroIO = true
                case "G":
                    guard let raw = takeValue(c) else { return .failure(ParseError(message: "nc: option requires an argument -- G\n")) }
                    switch parseNonNegativeInt(raw, flag: c) {
                    case .success(let v): opts.connectTimeoutSec = v
                    case .failure(let e): return .failure(e)
                    }
                case "w":
                    guard let raw = takeValue(c) else { return .failure(ParseError(message: "nc: option requires an argument -- w\n")) }
                    switch parseNonNegativeInt(raw, flag: c) {
                    case .success(let v): opts.idleTimeoutSec = v
                    case .failure(let e): return .failure(e)
                    }
                case "q":
                    guard let raw = takeValue(c) else { return .failure(ParseError(message: "nc: option requires an argument -- q\n")) }
                    switch parseNonNegativeInt(raw, flag: c) {
                    case .success(let v): opts.quitAfterEOFSec = v
                    case .failure(let e): return .failure(e)
                    }
                case "p":
                    guard let raw = takeValue(c) else { return .failure(ParseError(message: "nc: option requires an argument -- p\n")) }
                    opts.sourcePort = raw
                case "s":
                    guard let raw = takeValue(c) else { return .failure(ParseError(message: "nc: option requires an argument -- s\n")) }
                    opts.sourceAddr = raw
                default:
                    return .failure(ParseError(message: "nc: invalid option -- \(c)\n" + usage + "\n"))
                }
            }
        }
        return .success(opts)
    }

    static func run(_ argv: [String],
                    input: [UInt8] = [],
                    isCancelled: () -> Bool,
                    output: (String) -> Void) -> Int32 {
        let opts: Options
        switch parse(argv) {
        case .success(let parsed): opts = parsed
        case .failure(let err):
            output(err.message)
            return 1
        }
        if opts.help {
            output(usage + "\n")
            return 0
        }
        if opts.ipv4Only && opts.ipv6Only {
            output("nc: cannot specify both -4 and -6\n")
            return 1
        }
        if opts.listen {
            return runListen(opts, isCancelled: isCancelled, output: output)
        }
        guard opts.positionals.count >= 2 else {
            output(usage + "\n")
            return 1
        }
        let host = opts.positionals[0]
        let port = opts.positionals[1]
        return runConnect(host: host, port: port, opts: opts, input: input,
                          isCancelled: isCancelled, output: output)
    }

    private static func makeHints(_ opts: Options, passive: Bool) -> addrinfo {
        var hints = addrinfo()
        if opts.ipv4Only {
            hints.ai_family = AF_INET
        } else if opts.ipv6Only {
            hints.ai_family = AF_INET6
        } else {
            hints.ai_family = AF_UNSPEC
        }
        hints.ai_socktype = opts.udp ? SOCK_DGRAM : SOCK_STREAM
        hints.ai_protocol = opts.udp ? IPPROTO_UDP : IPPROTO_TCP
        if opts.numeric {
            hints.ai_flags |= AI_NUMERICHOST
        }
        if passive {
            hints.ai_flags |= AI_PASSIVE
        }
        return hints
    }

    private static func setNonBlocking(_ fd: Int32, enabled: Bool) {
        let flags = fcntl(fd, F_GETFL, 0)
        guard flags >= 0 else { return }
        let updated = enabled ? (flags | O_NONBLOCK) : (flags & ~O_NONBLOCK)
        _ = fcntl(fd, F_SETFL, updated)
    }

    private static func connectWithTimeout(_ fd: Int32,
                                           addr: UnsafePointer<sockaddr>,
                                           addrLen: socklen_t,
                                           timeoutSec: Int?,
                                           isCancelled: () -> Bool) -> Int32 {
        setNonBlocking(fd, enabled: true)
        let rc = Darwin.connect(fd, addr, addrLen)
        if rc == 0 {
            setNonBlocking(fd, enabled: false)
            return 0
        }
        if errno != EINPROGRESS {
            let err = errno
            setNonBlocking(fd, enabled: false)
            return err
        }

        let deadline = timeoutSec.map { Date(timeIntervalSinceNow: TimeInterval($0)) }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        while true {
            if isCancelled() {
                setNonBlocking(fd, enabled: false)
                return EINTR
            }
            var sliceMs: Int32 = 200
            if let deadline {
                let remaining = deadline.timeIntervalSinceNow
                if remaining <= 0 {
                    setNonBlocking(fd, enabled: false)
                    return ETIMEDOUT
                }
                sliceMs = Int32(min(200.0, max(1.0, remaining * 1000.0)))
            }
            pfd.revents = 0
            let pr = Darwin.poll(&pfd, 1, sliceMs)
            if pr > 0 {
                var soErr: Int32 = 0
                var len = socklen_t(MemoryLayout<Int32>.size)
                if getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &len) < 0 {
                    let err = errno
                    setNonBlocking(fd, enabled: false)
                    return err
                }
                setNonBlocking(fd, enabled: false)
                return soErr
            } else if pr < 0 && errno != EINTR {
                let err = errno
                setNonBlocking(fd, enabled: false)
                return err
            }
        }
    }

    private static func bindSource(fd: Int32, opts: Options, family: Int32, output: (String) -> Void) -> Bool {
        guard opts.sourceAddr != nil || opts.sourcePort != nil else { return true }
        var hints = addrinfo()
        hints.ai_family = family
        hints.ai_socktype = opts.udp ? SOCK_DGRAM : SOCK_STREAM
        hints.ai_protocol = opts.udp ? IPPROTO_UDP : IPPROTO_TCP
        hints.ai_flags = AI_PASSIVE
        var res: UnsafeMutablePointer<addrinfo>?
        let gai = getaddrinfo(opts.sourceAddr, opts.sourcePort, &hints, &res)
        guard gai == 0, let addr = res else {
            output("nc: getaddrinfo: \(String(cString: gai_strerror(gai)))\n")
            return false
        }
        defer { freeaddrinfo(res) }
        if Darwin.bind(fd, addr.pointee.ai_addr, addr.pointee.ai_addrlen) < 0 {
            output("nc: bind failed: \(String(cString: strerror(errno)))\n")
            return false
        }
        return true
    }

    private static func runConnect(host: String,
                                   port: String,
                                   opts: Options,
                                   input: [UInt8],
                                   isCancelled: () -> Bool,
                                   output: (String) -> Void) -> Int32 {
        var hints = makeHints(opts, passive: false)
        var res0: UnsafeMutablePointer<addrinfo>?
        let gai = getaddrinfo(host, port, &hints, &res0)
        guard gai == 0, let first = res0 else {
            output("nc: getaddrinfo: \(String(cString: gai_strerror(gai)))\n")
            return 1
        }
        defer { freeaddrinfo(res0) }

        let connectTimeout = opts.connectTimeoutSec ?? opts.idleTimeoutSec
        var connectedFd: Int32 = -1
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let info = cursor {
            if isCancelled() { return 130 }
            let fd = Darwin.socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
            if fd < 0 {
                cursor = info.pointee.ai_next
                continue
            }
            if !bindSource(fd: fd, opts: opts, family: info.pointee.ai_family, output: output) {
                Darwin.close(fd)
                return 1
            }
            let err = connectWithTimeout(fd,
                                         addr: info.pointee.ai_addr,
                                         addrLen: info.pointee.ai_addrlen,
                                         timeoutSec: connectTimeout,
                                         isCancelled: isCancelled)
            if err == 0 {
                connectedFd = fd
                break
            }
            if opts.verbose {
                let proto = opts.udp ? "udp" : "tcp"
                output("nc: connect to \(host) port \(port) (\(proto)) failed: \(String(cString: strerror(err)))\n")
            }
            Darwin.close(fd)
            if err == EINTR && isCancelled() { return 130 }
            cursor = info.pointee.ai_next
        }

        guard connectedFd >= 0 else { return 1 }
        defer { Darwin.close(connectedFd) }

        if opts.verbose {
            let proto = opts.udp ? "udp" : "tcp"
            output("Connection to \(host) port \(port) [\(proto)] succeeded!\n")
        }
        if opts.zeroIO {
            return 0
        }
        if !input.isEmpty {
            var offset = 0
            while offset < input.count {
                if isCancelled() { return 130 }
                let written: Int = input.withUnsafeBytes { raw in
                    Darwin.write(connectedFd, raw.baseAddress?.advanced(by: offset), input.count - offset)
                }
                if written > 0 {
                    offset += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
            if opts.shutdownOnEOF {
                _ = Darwin.shutdown(connectedFd, SHUT_WR)
            }
        } else if opts.shutdownOnEOF {
            _ = Darwin.shutdown(connectedFd, SHUT_WR)
        }
        return drainSocket(connectedFd, opts: opts, isCancelled: isCancelled, output: output)
    }

    private static func runListen(_ opts: Options,
                                  isCancelled: () -> Bool,
                                  output: (String) -> Void) -> Int32 {
        let host: String?
        let port: String
        if opts.positionals.count == 1 {
            host = opts.sourceAddr
            port = opts.positionals[0]
        } else if opts.positionals.count >= 2 {
            host = opts.positionals[0]
            port = opts.positionals[1]
        } else {
            output(usage + "\n")
            return 1
        }
        var hints = makeHints(opts, passive: true)
        var res0: UnsafeMutablePointer<addrinfo>?
        let gai = getaddrinfo(host, port, &hints, &res0)
        guard gai == 0, let first = res0 else {
            output("nc: getaddrinfo: \(String(cString: gai_strerror(gai)))\n")
            return 1
        }
        defer { freeaddrinfo(res0) }

        let listenFd = Darwin.socket(first.pointee.ai_family, first.pointee.ai_socktype, first.pointee.ai_protocol)
        guard listenFd >= 0 else {
            output("nc: socket failed: \(String(cString: strerror(errno)))\n")
            return 1
        }
        defer { Darwin.close(listenFd) }
        var reuse: Int32 = 1
        _ = setsockopt(listenFd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        if Darwin.bind(listenFd, first.pointee.ai_addr, first.pointee.ai_addrlen) < 0 {
            output("nc: bind failed: \(String(cString: strerror(errno)))\n")
            return 1
        }
        if opts.udp {
            return drainSocket(listenFd, opts: opts, isCancelled: isCancelled, output: output)
        }
        guard Darwin.listen(listenFd, 5) == 0 else {
            output("nc: listen failed: \(String(cString: strerror(errno)))\n")
            return 1
        }
        repeat {
            let client = acceptWithCancel(listenFd, timeoutSec: opts.idleTimeoutSec, isCancelled: isCancelled)
            if client == -2 { return 130 }
            if client == -3 { return 1 } // timeout
            guard client >= 0 else { return 1 }
            let rc = drainSocket(client, opts: opts, isCancelled: isCancelled, output: output)
            Darwin.close(client)
            if rc != 0 && !opts.keepListening { return rc }
        } while opts.keepListening && !isCancelled()
        return isCancelled() ? 130 : 0
    }

    private static func acceptWithCancel(_ listenFd: Int32,
                                         timeoutSec: Int?,
                                         isCancelled: () -> Bool) -> Int32 {
        let deadline = timeoutSec.map { Date(timeIntervalSinceNow: TimeInterval($0)) }
        var pfd = pollfd(fd: listenFd, events: Int16(POLLIN), revents: 0)
        while true {
            if isCancelled() { return -2 }
            var sliceMs: Int32 = 200
            if let deadline {
                let remaining = deadline.timeIntervalSinceNow
                if remaining <= 0 { return -3 }
                sliceMs = Int32(min(200.0, max(1.0, remaining * 1000.0)))
            }
            pfd.revents = 0
            let pr = Darwin.poll(&pfd, 1, sliceMs)
            if pr > 0 {
                return Darwin.accept(listenFd, nil, nil)
            } else if pr < 0 && errno != EINTR {
                return -1
            }
        }
    }

    private static func drainSocket(_ fd: Int32,
                                    opts: Options,
                                    isCancelled: () -> Bool,
                                    output: (String) -> Void) -> Int32 {
        if opts.shutdownOnEOF {
            _ = Darwin.shutdown(fd, SHUT_WR)
        }
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        var lastActivity = Date()
        while true {
            if isCancelled() { return 130 }
            var sliceMs: Int32 = 200
            if let idle = opts.idleTimeoutSec {
                let remaining = TimeInterval(idle) - Date().timeIntervalSince(lastActivity)
                if remaining <= 0 {
                    return 0
                }
                sliceMs = Int32(min(200.0, max(1.0, remaining * 1000.0)))
            }
            pfd.revents = 0
            let pr = Darwin.poll(&pfd, 1, sliceMs)
            if pr > 0 {
                let n = Darwin.recv(fd, &buffer, buffer.count, 0)
                if n > 0 {
                    lastActivity = Date()
                    let text = String(decoding: buffer[..<n], as: UTF8.self)
                    output(text)
                } else if n == 0 {
                    if let q = opts.quitAfterEOFSec, q > 0 {
                        Thread.sleep(forTimeInterval: TimeInterval(q))
                    }
                    return 0
                } else if errno != EINTR && errno != EAGAIN && errno != EWOULDBLOCK {
                    if opts.verbose {
                        output("nc: read failed: \(String(cString: strerror(errno)))\n")
                    }
                    return 1
                }
            } else if pr < 0 && errno != EINTR {
                return 1
            }
        }
    }
}
