import Foundation

/// Runs a program found on PATH and returns all it prints.
public enum CommandOutput {
    /// The output is read to its end before the program is waited for. A pipe
    /// holds about 64 KB: a program that prints more stops until someone reads,
    /// so waiting first would never return (#4).
    public static func of(_ arguments: [String]) throws -> (data: Data, status: Int32) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.standardError
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (data, process.terminationStatus)
    }
}
