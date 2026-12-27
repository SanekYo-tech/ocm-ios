import Foundation

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// Traps, signals and the job table: trap, kill, jobs, wait, disown.

extension BashInterpreter {

    // MARK: - trap

    func trapDisplayName(_ trap: BashTrap) -> String {
        switch trap {
        case .exit: return "EXIT"
        case .debug: return "DEBUG"
        case .return: return "RETURN"
        case .err: return "ERR"
        case .signal(let number):
            return "SIG" + (BashSignals.name(of: number) ?? String(number))
        }
    }

    func parseTrapSpec(_ spec: String) -> BashTrap? {
        switch spec {
        case "EXIT", "0": return .exit
        case "DEBUG": return .debug
        case "RETURN": return .return
        case "ERR": return .err
        default: break
        }
        guard let number = BashSignals.number(of: spec) else { return nil }
        if number < 1 || number > 64 { return nil }
        return .signal(number)
    }

    func orderedTraps() -> [BashTrap] {
        var result: [BashTrap] = []
        if state.traps[.exit] != nil { result.append(.exit) }
        let signals = state.traps.keys.compactMap { trap -> Int32? in
            if case .signal(let number) = trap { return number }
            return nil
        }.sorted()
        for number in signals { result.append(.signal(number)) }
        if state.traps[.err] != nil { result.append(.err) }
        if state.traps[.debug] != nil { result.append(.debug) }
        if state.traps[.return] != nil { result.append(.return) }
        return result
    }

    func trapProgramText(_ program: BashProgram) -> String {
        return describeProgram(program)
    }

    func printTrap(_ trap: BashTrap, program: BashProgram) {
        var text = "trap -- '"
        let raw = program.isEmpty ? "" : trapProgramText(program)
        text += raw.replacingOccurrences(of: "'", with: "'\\''")
        text += "' \(trapDisplayName(trap))\n"
        write(text, to: 1)
    }

    func builtinTrap(_ arguments: [String]) throws -> Int32 {
        var args = arguments
        if args.isEmpty {
            for trap in orderedTraps() {
                if let program = state.traps[trap] { printTrap(trap, program: program) }
            }
            return 0
        }
        if args[0] == "-l" {
            write(BashSignals.listText(), to: 1)
            return 0
        }
        if args[0] == "-p" {
            let specs = Array(args.dropFirst())
            if specs.isEmpty {
                for trap in orderedTraps() {
                    if let program = state.traps[trap] { printTrap(trap, program: program) }
                }
                return 0
            }
            var status: Int32 = 0
            for spec in specs {
                guard let trap = parseTrapSpec(spec) else {
                    reportBuiltinError("trap", "\(spec): invalid signal specification")
                    status = 1
                    continue
                }
                if let program = state.traps[trap] { printTrap(trap, program: program) }
            }
            return status
        }
        if args[0] == "--" { args.removeFirst() }
        // `trap - spec...` resets.
        if args[0] == "-" {
            let specs = Array(args.dropFirst())
            var status: Int32 = 0
            for spec in specs {
                guard let trap = parseTrapSpec(spec) else {
                    reportBuiltinError("trap", "\(spec): invalid signal specification")
                    status = 1
                    continue
                }
                state.traps.removeValue(forKey: trap)
            }
            return status
        }
        let action = args[0]
        let specs = Array(args.dropFirst())
        if specs.isEmpty {
            return 0
        }
        let program: BashProgram
        if action.isEmpty {
            program = BashProgram()
        } else {
            do {
                program = try BashParser.parse(action, options: BashParserOptions(extendedGlobbing: state.options.extglob))
            } catch let error as BashSyntaxError {
                writeError("\(state.scriptName): trap: line \(error.position.line): \(error.message)\n")
                return 2
            } catch {
                return 2
            }
        }
        var status: Int32 = 0
        for spec in specs {
            guard let trap = parseTrapSpec(spec) else {
                reportBuiltinError("trap", "\(spec): invalid signal specification")
                status = 1
                continue
            }
            state.traps[trap] = program
        }
        return status
    }

    // MARK: - kill

    func builtinKill(_ arguments: [String]) throws -> Int32 {
        var args = arguments
        if args.isEmpty {
            reportUsage("kill: usage: kill [-s sigspec | -n signum | -sigspec] pid | jobspec ... or kill -l [sigspec]")
            return 2
        }
        if args[0] == "-l" || args[0] == "-L" {
            let specs = Array(args.dropFirst())
            if specs.isEmpty {
                write(BashSignals.listText(), to: 1)
                return 0
            }
            var status: Int32 = 0
            for spec in specs {
                if let number = Int32(spec) {
                    var value = number
                    if value > 128 { value -= 128 }
                    if let name = BashSignals.name(of: value) {
                        write(name + "\n", to: 1)
                    } else {
                        reportBuiltinError("kill", "\(spec): invalid signal specification")
                        status = 1
                    }
                } else {
                    let upper = spec.uppercased()
                    let stripped = upper.hasPrefix("SIG") ? String(upper.dropFirst(3)) : upper
                    if let number = BashSignals.numbersByName[stripped] {
                        write("\(number)\n", to: 1)
                    } else {
                        reportBuiltinError("kill", "\(spec): invalid signal specification")
                        status = 1
                    }
                }
            }
            return status
        }
        var signal: Int32 = 15
        var targets: [String] = []
        var index = 0
        var signalSet = false
        while index < args.count {
            let arg = args[index]
            if arg == "--" {
                index += 1
                targets.append(contentsOf: args[index...])
                break
            }
            if arg == "-s" || arg == "-n" {
                guard index + 1 < args.count else {
                    reportUsage("kill: usage: kill [-s sigspec | -n signum | -sigspec] pid | jobspec ... or kill -l [sigspec]")
                    return 2
                }
                let spec = args[index + 1]
                index += 2
                if arg == "-n" {
                    guard let number = Int32(spec), number >= 0, number <= 64 else {
                        reportBuiltinError("kill", "\(spec): invalid signal specification")
                        return 1
                    }
                    signal = number
                } else {
                    guard let number = BashSignals.number(of: spec), number >= 0, number <= 64 else {
                        reportBuiltinError("kill", "\(spec): invalid signal specification")
                        return 1
                    }
                    signal = number
                }
                signalSet = true
                continue
            }
            if arg.hasPrefix("-") && arg.count > 1 && !signalSet {
                let spec = String(arg.dropFirst())
                if let number = Int32(spec) {
                    if number < 0 || number > 64 {
                        reportBuiltinError("kill", "\(spec): invalid signal specification")
                        return 1
                    }
                    signal = number
                } else if let number = BashSignals.number(of: spec), number > 0, number <= 64 {
                    signal = number
                } else {
                    reportBuiltinError("kill", "\(spec): invalid signal specification")
                    return 1
                }
                signalSet = true
                index += 1
                continue
            }
            targets.append(arg)
            index += 1
        }
        if targets.isEmpty {
            reportUsage("kill: usage: kill [-s sigspec | -n signum | -sigspec] pid | jobspec ... or kill -l [sigspec]")
            return 2
        }
        var status: Int32 = 0
        for target in targets {
            var pid: Int32?
            if target.hasPrefix("%") {
                guard let jobPID = resolveJobSpec(target) else {
                    reportBuiltinError("kill", "\(target): no such job")
                    status = 1
                    continue
                }
                pid = jobPID
            } else if let number = Int32(target) {
                pid = number
            } else {
                reportBuiltinError("kill", "\(target): arguments must be process or job IDs")
                status = 1
                continue
            }
            guard let processID = pid else { continue }
            if processID == facts.processIdentifier {
                if signal == 0 { continue }
                runtime.queueSignal(signal)
                continue
            }
            if let process = backgroundProcesses[processID] ?? runtime.process(for: processID) {
                if signal == 0 { continue }
                switch signal {
                case 9: process.kill()
                case 15: process.terminate()
                default:
                    if processID < 900_000 {
                        _ = posixKill(processID, signal)
                    }
                }
                continue
            }
            if posixKill(processID, 0) != 0 && errno == ESRCH {
                reportBuiltinError("kill", "(\(processID)) - No such process")
                status = 1
                continue
            }
            if signal != 0 {
                if posixKill(processID, signal) != 0 && errno == ESRCH {
                    reportBuiltinError("kill", "(\(processID)) - No such process")
                    status = 1
                }
            }
        }
        return status
    }

    // MARK: - job lookup and jobs

    func resolveJobSpec(_ spec: String) -> Int32? {
        guard spec.hasPrefix("%") else { return nil }
        let body = String(spec.dropFirst())
        if body == "" || body == "+" || body == "%" {
            return state.jobs.last?.identifier
        }
        if body == "-" {
            return state.jobs.count >= 2 ? state.jobs[state.jobs.count - 2].identifier : nil
        }
        if let number = Int(body), number >= 1, number <= state.jobs.count {
            return state.jobs[number - 1].identifier
        }
        for job in state.jobs.reversed() {
            if job.command.hasPrefix(body) { return job.identifier }
        }
        return nil
    }

    func refreshJobStates() {
        for index in 0..<state.jobs.count {
            let identifier = state.jobs[index].identifier
            if let process = backgroundProcesses[identifier] ?? runtime.process(for: identifier) {
                if process.hasEnded {
                    state.jobs[index].state = .done
                }
            }
        }
    }

    func checkMonitorNotifications() {
        guard state.monitor else { return }
        refreshJobStates()
        for index in 0..<state.jobs.count {
            let job = state.jobs[index]
            if job.state == .done && !notifiedJobs.contains(job.identifier) {
                notifiedJobs.insert(job.identifier)
                let marker = index == state.jobs.count - 1 ? "+" : (index == state.jobs.count - 2 ? "-" : " ")
                let stateText = "Done"
                let padding = String(repeating: " ", count: max(0, 24 - stateText.count))
                writeError("[\(index + 1)]\(marker)  \(stateText)\(padding)\(job.command)\n")
            }
        }
    }

    func builtinJobs(_ arguments: [String]) -> Int32 {
        var args = arguments
        var pidOnly = false
        var longFormat = false
        var runningOnly = false
        var stoppedOnly = false
        var specs: [String] = []
        for arg in args {
            if arg == "--" { continue }
            if arg.hasPrefix("-") && arg.count > 1 {
                for char in arg.dropFirst() {
                    switch char {
                    case "p": pidOnly = true
                    case "l": longFormat = true
                    case "r": runningOnly = true
                    case "s": stoppedOnly = true
                    case "n": break
                    default: break
                    }
                }
            } else if arg.hasPrefix("%") {
                specs.append(arg)
            }
        }
        args.removeAll()
        refreshJobStates()
        var indices: [Int] = Array(state.jobs.indices)
        if let spec = specs.first {
            guard state.jobs.indices.contains(where: { "%\($0 + 1)" == spec || resolveJobSpec(spec) == state.jobs[$0].identifier }) else {
                reportBuiltinError("jobs", "\(spec): no such job")
                return 1
            }
            indices = state.jobs.indices.filter { resolveJobSpec(spec) == state.jobs[$0].identifier }
        }
        for index in indices {
            let job = state.jobs[index]
            if runningOnly && job.state != .running { continue }
            if stoppedOnly && job.state != .stopped { continue }
            if pidOnly {
                write("\(job.identifier)\n", to: 1)
                continue
            }
            let marker: String
            if index == state.jobs.count - 1 { marker = "+" }
            else if index == state.jobs.count - 2 { marker = "-" }
            else { marker = " " }
            let stateText: String
            switch job.state {
            case .running: stateText = "Running"
            case .done: stateText = "Done"
            case .stopped: stateText = "Stopped"
            }
            let padding = String(repeating: " ", count: max(0, 24 - stateText.count))
            var line = "[\(index + 1)]\(marker)  \(stateText)\(padding)\(job.command)"
            if job.state == .running { line += " &" }
            if longFormat {
                line = "[\(index + 1)]\(marker)  \(job.identifier) \(stateText)\(padding)\(job.command)"
            }
            write(line + "\n", to: 1)
        }
        return 0
    }

    // MARK: - wait

    func removeJob(identifier: Int32) {
        state.jobs.removeAll { $0.identifier == identifier }
        backgroundProcesses.removeValue(forKey: identifier)
        runtime.unregister(identifier)
    }

    func builtinWait(_ arguments: [String]) -> Int32 {
        var args = arguments
        var waitAny = false
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "--" { index += 1; break }
            if arg == "-n" { waitAny = true; index += 1; continue }
            if arg == "-f" { index += 1; continue }
            break
        }
        let targets = Array(args[index...])
        if targets.isEmpty {
            // Wait for all background jobs; bash returns 0.
            while let process = backgroundProcesses.values.first {
                _ = process.wait()
                checkMonitorNotifications()
                removeJob(identifier: process.identifier)
            }
            return 0
        }
        var lastStatus: Int32 = 0
        for target in targets {
            var identifier: Int32?
            if target.hasPrefix("%") {
                guard let jobPID = resolveJobSpec(target) else {
                    reportBuiltinError("wait", "\(target): no such job")
                    lastStatus = 127
                    continue
                }
                identifier = jobPID
            } else if let pid = Int32(target) {
                identifier = pid
            } else {
                reportBuiltinError("wait", "\(target): arguments must be process or job IDs")
                lastStatus = 2
                continue
            }
            guard let processID = identifier else { continue }
            guard let process = backgroundProcesses[processID] ?? runtime.process(for: processID),
                  processID != facts.processIdentifier else {
                reportBuiltinError("wait", "pid \(processID) is not a child of this shell")
                lastStatus = 127
                continue
            }
            let raw = process.wait()
            let status = decodeWaitStatus(raw)
            checkMonitorNotifications()
            removeJob(identifier: processID)
            lastStatus = status
            _ = waitAny
        }
        return lastStatus
    }

    // MARK: - disown

    func builtinDisown(_ arguments: [String]) -> Int32 {
        var args = arguments
        var all = false
        var keep = false
        var runningOnly = false
        var specs: [String] = []
        for arg in args {
            if arg == "--" { continue }
            if arg.hasPrefix("-") && arg.count > 1 {
                for char in arg.dropFirst() {
                    switch char {
                    case "a": all = true
                    case "h": keep = true
                    case "r": runningOnly = true
                    default: break
                    }
                }
            } else {
                specs.append(arg)
            }
        }
        _ = keep
        if all {
            state.jobs.removeAll()
            return 0
        }
        if specs.isEmpty {
            if !state.jobs.isEmpty {
                let index = state.jobs.count - 1
                if !runningOnly || state.jobs[index].state == .running {
                    state.jobs.remove(at: index)
                }
            }
            return 0
        }
        var status: Int32 = 0
        for spec in specs {
            guard let identifier = resolveJobSpec(spec) else {
                reportBuiltinError("disown", "\(spec): no such job")
                status = 1
                continue
            }
            state.jobs.removeAll { $0.identifier == identifier }
        }
        return status
    }
}
