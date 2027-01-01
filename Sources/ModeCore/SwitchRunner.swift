import Darwin
import Foundation

public protocol SwitchDriver: Sendable {
    func state(_ item: TrustedSwitch) throws -> SwitchState
    func set(_ item: TrustedSwitch) throws
}

public enum SwitchRunner {
    private static let pollInterval = 0.5

    public static func apply(
        _ items: [TrustedSwitch], driver: some SwitchDriver, beforeChange: () throws -> Void
    ) throws {
        for item in items {
            switch try driver.state(item) {
            case .unknown: throw SwitchError.unknownState(item.definition.name)
            case item.step.target: continue
            default: break
            }
            try beforeChange()
            try driver.set(item)
            try confirm(item, driver: driver)
        }
        if items.count > 1 {
            try verify(items, driver: driver)
        }
    }

    public static func verify(_ items: [TrustedSwitch], driver: some SwitchDriver) throws {
        for item in items {
            guard try driver.state(item) == item.step.target else {
                throw SwitchError.notConfirmed(item.definition.name, turnOn: item.turnOn)
            }
        }
    }

    private static func confirm(_ item: TrustedSwitch, driver: some SwitchDriver) throws {
        let deadline = ContinuousClock.now + .seconds(item.definition.timeoutSeconds)
        while true {
            if let state = try? driver.state(item), state == item.step.target { return }
            guard ContinuousClock.now < deadline else {
                throw SwitchError.notConfirmed(item.definition.name, turnOn: item.turnOn)
            }
            Thread.sleep(forTimeInterval: pollInterval)
        }
    }
}

public enum CommandRunner {
    public static let outputLimit = 65_536

    public struct Result: Equatable, Sendable {
        public let exitCode: Int
        public let output: Data
    }

    public enum Failure: Error, Equatable, Sendable, LocalizedError {
        case notAllowed(String), launch, timedOut, outputTooLarge, interrupted

        public var errorDescription: String? {
            switch self {
            case .notAllowed(let reason): reason
            case .launch: "It couldn’t be launched."
            case .timedOut: "It timed out and was stopped."
            case .outputTooLarge: "It returned too much output and was stopped."
            case .interrupted: "It ended unexpectedly."
            }
        }
    }

    public static func executableIssue(_ path: String) -> String? {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        if let issue = SwitchProgram.pathIssue(path) ?? SwitchProgram.pathIssue(resolved) { return issue }
        var info = stat()
        guard stat(resolved, &info) == 0, info.st_mode & S_IFMT == S_IFREG, access(resolved, X_OK) == 0 else {
            return "The executable is missing."
        }
        guard info.st_mode & 0o6002 == 0, info.st_uid == 0 || info.st_uid == getuid() else {
            return "The executable must belong to you or root, not run with raised privileges and not be writable by everyone."
        }
        return nil
    }

    public static func run(_ command: [String], timeoutSeconds: Int, capturesOutput: Bool) throws -> Result {
        guard let program = command.first else { throw Failure.launch }
        if let issue = executableIssue(program) { throw Failure.notAllowed(issue) }

        var ends: [Int32] = [-1, -1]
        guard pipe(&ends) == 0 else { throw Failure.launch }
        let reader = ends[0]
        defer { close(reader) }
        let pid: pid_t
        do {
            defer { close(ends[1]) }
            guard fcntl(reader, F_SETFL, O_NONBLOCK) == 0 else { throw Failure.launch }
            pid = try spawn(command, output: capturesOutput ? ends[1] : nil)
        }

        let deadline = ContinuousClock.now + .seconds(timeoutSeconds)
        var output = Data()
        while true {
            var status: Int32 = 0
            let finished = waitpid(pid, &status, WNOHANG)
            guard drain(reader, into: &output) else {
                if finished == 0 { stop(pid) }
                throw Failure.outputTooLarge
            }
            if finished == pid {
                guard status & 0x7F == 0 else { throw Failure.interrupted }
                return Result(exitCode: Int((status >> 8) & 0xFF), output: output)
            }
            guard finished == 0 else { throw Failure.interrupted }
            guard ContinuousClock.now < deadline else {
                stop(pid)
                throw Failure.timedOut
            }
            usleep(20_000)
        }
    }

    private static func spawn(_ command: [String], output: Int32?) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw Failure.launch }
        defer { posix_spawn_file_actions_destroy(&actions) }
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { throw Failure.launch }
        defer { posix_spawnattr_destroy(&attributes) }

        var defaultSignals = sigset_t()
        sigemptyset(&defaultSignals)
        for signal in [SIGPIPE, SIGINT, SIGTERM, SIGHUP] { sigaddset(&defaultSignals, signal) }
        var blockedSignals = sigset_t()
        sigemptyset(&blockedSignals)
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK

        let outputReady = if let output {
            posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO)
        } else {
            posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        }
        guard outputReady == 0,
              posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0,
              posix_spawnattr_setsigdefault(&attributes, &defaultSignals) == 0,
              posix_spawnattr_setsigmask(&attributes, &blockedSignals) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0,
              posix_spawnattr_setflags(&attributes, Int16(flags)) == 0 else { throw Failure.launch }

        let environment = [
            "PATH=/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME=\(NSHomeDirectory())",
            "USER=\(NSUserName())",
            "LOGNAME=\(NSUserName())",
            "TMPDIR=\(NSTemporaryDirectory())",
            "LANG=en_US.UTF-8",
        ]
        var arguments: [UnsafeMutablePointer<CChar>?] = command.map { strdup($0) }
        var variables: [UnsafeMutablePointer<CChar>?] = environment.map { strdup($0) }
        defer { (arguments + variables).forEach { free($0) } }
        arguments.append(nil)
        variables.append(nil)

        var pid: pid_t = 0
        guard posix_spawn(&pid, command[0], &actions, &attributes, arguments, variables) == 0 else {
            throw Failure.launch
        }
        return pid
    }

    private static func drain(_ descriptor: Int32, into output: inout Data) -> Bool {
        let size = 4096
        var buffer = [UInt8](repeating: 0, count: size)
        while true {
            let count = read(descriptor, &buffer, size)
            guard count > 0 else { return true }
            output.append(contentsOf: buffer.prefix(count))
            guard output.count <= outputLimit else { return false }
        }
    }

    private static func stop(_ pid: pid_t) {
        kill(-pid, SIGTERM)
        usleep(500_000)
        kill(-pid, SIGKILL)
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1, errno == EINTR {}
    }
}
