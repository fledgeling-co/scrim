import Foundation

/// A second OS process that takes the App Group refresh lock and holds it — the actor spec
/// A11b needs, because an implementation whose serialisation is in-process only passes A11
/// and must fail A11b.
///
/// Usage: `ScrimLockProbe <lock-file-path> <ready-file-path> <hold-seconds>`
/// It takes an exclusive `flock`, writes the ready file so the test knows the lock is held,
/// waits, then releases by exiting.
let arguments = CommandLine.arguments
guard arguments.count == 4,
    let holdSeconds = Double(arguments[3])
else {
    FileHandle.standardError.write(Data("usage: ScrimLockProbe <lock-file> <ready-file> <hold-seconds>\n".utf8))
    exit(2)
}

let lockPath = arguments[1]
let readyPath = arguments[2]

let descriptor = open(lockPath, O_CREAT | O_RDWR, 0o600)
guard descriptor >= 0 else {
    FileHandle.standardError.write(Data("cannot open \(lockPath)\n".utf8))
    exit(3)
}
guard flock(descriptor, LOCK_EX) == 0 else {
    FileHandle.standardError.write(Data("cannot lock \(lockPath)\n".utf8))
    exit(4)
}

FileManager.default.createFile(atPath: readyPath, contents: Data("held\n".utf8))
Thread.sleep(forTimeInterval: holdSeconds)
flock(descriptor, LOCK_UN)
close(descriptor)
exit(0)
