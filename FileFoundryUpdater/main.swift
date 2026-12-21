import Darwin
import FileFoundryCore
import Foundation

private struct UpdaterArguments {
    let processIdentifier: pid_t
    let sourceAppURL: URL
    let destinationAppURL: URL
    let cleanupURL: URL

    init(arguments: [String]) throws {
        var values: [String: String] = [:]
        var index = 1
        while index < arguments.count {
            let key = arguments[index]
            guard key.hasPrefix("--"), index + 1 < arguments.count else {
                throw UpdaterError.invalidArguments
            }
            values[key] = arguments[index + 1]
            index += 2
        }

        guard
            let pidString = values["--pid"],
            let pid = Int32(pidString),
            let source = values["--source"],
            let destination = values["--destination"],
            let cleanup = values["--cleanup"]
        else {
            throw UpdaterError.invalidArguments
        }

        self.processIdentifier = pid
        self.sourceAppURL = URL(fileURLWithPath: source)
        self.destinationAppURL = URL(fileURLWithPath: destination)
        self.cleanupURL = URL(fileURLWithPath: cleanup)
    }
}

private enum UpdaterError: Error, CustomStringConvertible {
    case invalidArguments
    case invalidBundle(String)
    case timeoutWaitingForApp
    case commandFailed(String)
    case rollbackFailed(backupPath: String, cause: String)

    var description: String {
        switch self {
        case .invalidArguments:
            "Invalid updater arguments."
        case .invalidBundle(let reason):
            "Invalid bundle: \(reason)"
        case .timeoutWaitingForApp:
            "Timed out waiting for File Foundry to quit."
        case .commandFailed(let output):
            "Command failed: \(output)"
        case .rollbackFailed(let backupPath, let cause):
            "The update failed (\(cause)) and the previous File Foundry could not be restored. It is kept at \(backupPath)."
        }
    }
}

@main
private enum FileFoundryUpdater {
    static func main() {
        do {
            let arguments = try UpdaterArguments(arguments: CommandLine.arguments)
            try run(arguments)
            exit(EXIT_SUCCESS)
        } catch {
            fputs("FileFoundryUpdater: \(error)\n", stderr)
            exit(EXIT_FAILURE)
        }
    }

    private static func run(_ arguments: UpdaterArguments) throws {
        try validateAppBundle(arguments.sourceAppURL)
        try waitForAppToQuit(processIdentifier: arguments.processIdentifier)
        do {
            try replaceApp(source: arguments.sourceAppURL, destination: arguments.destinationAppURL)
        } catch {
            // The app already quit: bring the existing one back so the person is not left without it.
            var rollbackFailed = false
            if case .rollbackFailed? = error as? UpdaterError { rollbackFailed = true }
            if !rollbackFailed, FileManager.default.fileExists(atPath: arguments.destinationAppURL.path) {
                try? openApp(arguments.destinationAppURL)
            }
            throw error
        }
        try openApp(arguments.destinationAppURL)
        cleanup(arguments.cleanupURL)
    }

    private static func waitForAppToQuit(processIdentifier: pid_t) throws {
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            if kill(processIdentifier, 0) != 0 {
                return
            }
            usleep(200_000)
        }
        throw UpdaterError.timeoutWaitingForApp
    }

    /// Copies the staged app next to the destination, validates it there, then swaps with renames on the
    /// same volume. The old app is kept until the new one validates, and is never deleted if rollback fails.
    private static func replaceApp(source: URL, destination: URL) throws {
        let fileManager = FileManager.default
        guard source.pathExtension == "app", destination.pathExtension == "app" else {
            throw UpdaterError.invalidBundle("Source and destination must be app bundles.")
        }

        let directory = destination.deletingLastPathComponent()
        guard fileManager.isWritableFile(atPath: directory.path) else {
            throw UpdaterError.invalidBundle("\(directory.path) is not writable. Move File Foundry to a folder you can write to, or update it manually.")
        }

        let token = UUID().uuidString
        let newCopy = directory.appendingPathComponent(".FileFoundryNew-\(token).app", isDirectory: true)
        let backup = directory.appendingPathComponent(".FileFoundryPrevious-\(token).app", isDirectory: true)
        let rejected = directory.appendingPathComponent(".FileFoundryRejected-\(token).app", isDirectory: true)

        do {
            try fileManager.copyItem(at: source, to: newCopy)
            try validateAppBundle(newCopy)
        } catch {
            try? fileManager.removeItem(at: newCopy)
            throw error
        }

        let hadOldApp = fileManager.fileExists(atPath: destination.path)
        do {
            if hadOldApp { try fileManager.moveItem(at: destination, to: backup) }
            try fileManager.moveItem(at: newCopy, to: destination)
            try validateAppBundle(destination)
        } catch {
            try? fileManager.removeItem(at: newCopy)
            if hadOldApp {
                try rollback(destination: destination, backup: backup, rejected: rejected, cause: error)
            }
            throw error
        }

        if hadOldApp {
            do { try fileManager.removeItem(at: backup) } catch {
                fputs("FileFoundryUpdater: could not remove old copy at \(backup.path): \(error)\n", stderr)
            }
        }
    }

    private static func rollback(destination: URL, backup: URL, rejected: URL, cause: Error) throws {
        let fileManager = FileManager.default
        do {
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.moveItem(at: destination, to: rejected)
            }
            try fileManager.moveItem(at: backup, to: destination)
            try? fileManager.removeItem(at: rejected)
        } catch {
            throw UpdaterError.rollbackFailed(backupPath: backup.path, cause: "\(cause)")
        }
    }

    private static func validateAppBundle(_ appURL: URL) throws {
        try AppBundleValidator.validateFileFoundryAppBundle(at: appURL)
    }

    private static func openApp(_ appURL: URL) throws {
        _ = try runProcess("/usr/bin/open", [appURL.path])
    }

    private static func cleanup(_ cleanupURL: URL) {
        try? FileManager.default.removeItem(at: cleanupURL)
    }

    @discardableResult
    private static func runProcess(_ executablePath: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let output = String(data: data, encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else {
            throw UpdaterError.commandFailed(output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
