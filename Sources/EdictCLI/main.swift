import EdictKit
import Foundation

// The `edict` command. Everything it does is in `EdictCommandLine`, where it is tested; this file
// only connects it to the process's arguments and streams.
let status = EdictCommandLine.run(
    Array(CommandLine.arguments.dropFirst()),
    out: { FileHandle.standardOutput.write(Data($0.utf8)) },
    err: { FileHandle.standardError.write(Data($0.utf8)) }
)
exit(status)
