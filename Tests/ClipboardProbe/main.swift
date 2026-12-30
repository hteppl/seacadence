import AppKit

// Two instances of this tool use one private pasteboard. Neither instance sends
// system events. The receiver deliberately reads later than the old 350 ms timer.
private let oldText = "Before"
private let phrase = "Проверь GitHub Actions 👋"

private func pasteboard(_ id: UUID) -> NSPasteboard {
    NSPasteboard(name: .init("io.github.hteppl.Seacadence.test." + id.uuidString))
}

private func elapsed(_ start: UInt64) -> Double {
    Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
}

@MainActor
private func receive(_ id: UUID) -> Int32 {
    guard let line = readLine(), let sent = UInt64(line), sent <= DispatchTime.now().uptimeNanoseconds else { return 1 }
    let board = pasteboard(id)
    Thread.sleep(forTimeInterval: max(0, (700 - elapsed(sent)) / 1000))
    let delay = elapsed(sent)
    guard board.string(forType: .string) == phrase else { return 2 }
    print(String(format: "Read in a second process after %.1f ms", elapsed(sent)))
    return delay >= 600 ? 0 : 3
}

@MainActor
private func send() throws -> Int32 {
    let id = UUID()
    let board = pasteboard(id)
    defer { board.releaseGlobally() }
    board.prepareForNewContents(with: .currentHostOnly)
    guard board.setString(oldText, forType: .string) else { return 4 }
    let pipe = Pipe()
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = [id.uuidString]
    child.standardInput = pipe
    try child.run()
    defer {
        try? pipe.fileHandleForWriting.close()
        if child.isRunning { child.terminate() }
    }

    let own = AXUIElementCreateApplication(getpid())
    let target = TextInsertion.Target(pid: getpid(), window: own, field: own, selection: nil,
                                      traits: EditorTraits(electron: true))
    var sent: UInt64 = 0
    var unread = false
    let insertion = TextInsertion(
        pasteboard: board, focusedTarget: { target }, writeSelection: { _, _ in .failure },
        sendPaste: { pid in
            guard pid == getpid(), sent == 0 else { return false }
            sent = DispatchTime.now().uptimeNanoseconds
            do {
                try pipe.fileHandleForWriting.write(contentsOf: Data("\(sent)\n".utf8))
                return true
            } catch { return false }
        },
        sendTyping: { _, _ in false }
    )
    guard insertion.insert(phrase, into: insertion.capture(), onUnread: { unread = true }), sent != 0 else { return 5 }
    // Reading the data here would trigger the provider before the child does.
    let change = board.changeCount
    var restored: Double?
    while elapsed(sent) < 3000 {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.003))
        if restored == nil && board.changeCount != change { restored = elapsed(sent) }
        if restored != nil && !child.isRunning && elapsed(sent) > 1550 { break }
    }
    guard let restored, !child.isRunning, child.terminationStatus == 0, !unread,
          board.string(forType: .string) == oldText else { return 6 }
    print(String(format: "Restored the original after %.1f ms", restored))
    return restored < 1500 ? 0 : 7
}

if CommandLine.arguments.count == 2, let id = UUID(uuidString: CommandLine.arguments[1]) {
    exit(receive(id))
}
guard CommandLine.arguments.count == 1 else { exit(64) }
exit(try send())
