import AppKit
import Carbon.HIToolbox
import os

@MainActor
final class TextInsertion {
    struct Target: Equatable {
        let pid: pid_t
        let window: AXUIElement
        let field: AXUIElement
        var selection: NSRange?
        var bundleIdentifier: String? = nil
        var role: String? = nil

        var traits = EditorTraits()

        var kind: EditorKind {
            .classify(bundleID: bundleIdentifier, role: role, traits: traits)
        }
    }

    enum Change { case focus, selection }
    typealias FocusEvents = @MainActor (Target, @escaping @MainActor (Change) -> Void) -> AnyObject?

    @MainActor
    private final class Watch {
        let original: Target
        var draft: String?
        var terminal: TerminalInput?
        var writing = false
        var hasWritten = false
        var source: AnyObject?
        var invalidated: (@MainActor () -> Void)?
        var active: Bool { invalidated != nil }

        init(_ target: Target) { original = target }

        var expected: Target {
            var target = original
            if let draft { target.selection?.location += draft.utf16.count }
            return target
        }

        func changed() {
            let notify = invalidated
            invalidated = nil
            draft = nil
            source = nil
            notify?()
            terminal?.stop()
        }
    }

    private let pasteboard: NSPasteboard
    private let focusedTarget: @MainActor (EditorTraits?) -> Target?
    private let focusEvents: FocusEvents?
    private var currentWatch: Watch?
    private let readSelection: @MainActor (AXUIElement) -> String?
    private let writeSelection: @MainActor (AXUIElement, String) -> AXError
    private let rangeAccess: TextRangeAccess
    private let sendPaste: @MainActor (pid_t) -> Bool
    private let sendBackspace: @MainActor (pid_t) -> Bool
    private let sendTyping: @MainActor (String, pid_t) -> Bool
    private var pendingRestore: (change: Int, items: [NSPasteboardItem], provider: PasteProvider)?

    init(
        pasteboard: NSPasteboard = .general,
        focusedTarget: (@MainActor () -> Target?)? = nil,
        writeSelection: @escaping @MainActor (AXUIElement, String) -> AXError = TextInsertion.setSelection,
        sendPaste: @escaping @MainActor (pid_t) -> Bool = TextInsertion.postPaste,
        readSelection: @escaping @MainActor (AXUIElement) -> String? = TextInsertion.getSelection,
        focusEvents: FocusEvents? = nil,
        sendTyping: @escaping @MainActor (String, pid_t) -> Bool = UnicodeInput.post,
        rangeAccess: TextRangeAccess = .system,
        sendBackspace: @escaping @MainActor (pid_t) -> Bool = TextInsertion.postBackspace
    ) {
        self.pasteboard = pasteboard
        if let focusedTarget {
            self.focusedTarget = { _ in focusedTarget() }
        } else {
            self.focusedTarget = TextInsertion.readFocus
        }
        // A simulated focus source must never subscribe to a real process.
        self.focusEvents = focusEvents ?? (focusedTarget == nil ? AXFocusEvents.init : nil)
        self.readSelection = readSelection
        self.writeSelection = writeSelection
        self.rangeAccess = rangeAccess
        self.sendPaste = sendPaste
        self.sendBackspace = sendBackspace
        self.sendTyping = sendTyping
    }

    func capture() -> Target? {
        focusedTarget(nil)
    }

    private func stillFocused(_ target: Target) -> Bool {
        // Re-check the process, window, field, role, protection and cursor every
        // time. Only the optional editor classification is reused.
        focusedTarget(target.traits) == target
    }

    var terminalInput: TerminalInput? { currentWatch?.terminal }
    var supportsDrafts: Bool { currentWatch?.draft != nil || terminalInput != nil }

    func watch(_ target: Target?, liveMethod: InsertionMethod? = nil, invalidated: @escaping @MainActor () -> Void) {
        stopWatching()
        guard let target, focusEvents != nil || liveMethod != nil else { return }
        let watch = Watch(target)
        currentWatch = watch
        watch.invalidated = invalidated
        watch.source = focusEvents?(target) { [weak self, weak watch] change in
            guard let self, let watch else { return }
            if change == .selection, let terminal = watch.terminal {
                terminal.selectionChanged()
                return
            }
            // AX may deliver our range and caret notifications together, after
            // the write. A field/window change always invalidates the session.
            if change == .selection, watch.draft != nil,
               watch.writing || (watch.hasWritten && self.stillFocused(watch.expected)) { return }
            watch.changed()
        }
        if liveMethod == .automatic || liveMethod == .paste,
           target.kind == .terminal, EditorKind.isJetBrains(target.bundleIdentifier),
           (target.selection?.length ?? 0) == 0, watch.active {
            watch.terminal = TerminalInput(target: target, focus: { [weak self] in
                self?.focusedTarget(target.traits)
            }, read: rangeAccess.read, paste: { [weak self] text, field, consumed in
                self?.paste(text, into: field, onUnread: nil, consumed: consumed) == true
            }, erase: sendBackspace)
        } else if liveMethod == .automatic || liveMethod == .direct,
           target.kind == .native, target.role == kAXTextFieldRole || target.role == kAXTextAreaRole,
           let caret = target.selection, caret.length == 0, (0..<NSNotFound).contains(caret.location),
           let source = watch.source, (source as? AXFocusEvents)?.observesFocus != false,
           watch.active, rangeAccess.canEdit(target.field), rangeAccess.read(target.field, caret) == "" {
            watch.draft = ""
        }
        // Catch a change between initial capture and registration.
        if let terminal = watch.terminal {
            terminal.selectionChanged()
        } else if !stillFocused(target) {
            watch.changed()
        }
    }

    func stopWatching() {
        let watch = currentWatch
        currentWatch = nil
        watch?.invalidated = nil
        watch?.source = nil
        watch?.terminal?.stop()
    }

    func updateDraft(_ text: String) {
        if let terminalInput { return terminalInput.update(text) }
        guard let watch = currentWatch, let previous = watch.draft,
              !previous.utf8.elementsEqual(text.utf8) else { return }
        if !text.isEmpty {
            guard case .direct = InsertionPlan.choose(for: text, kind: .native, method: .direct) else { return }
        }
        if !revise(watch, from: previous, to: text) { watch.changed() }
    }

    private func revise(_ watch: Watch, from previous: String, to text: String) -> Bool {
        let expected = watch.expected
        let field = expected.field
        guard let start = watch.original.selection?.location, text.utf16.count < NSNotFound - start,
              stillFocused(expected) else { return false }
        func matches(_ draft: String) -> Bool {
            let range = NSRange(location: start, length: draft.utf16.count)
            return rangeAccess.read(field, range)?.utf8.elementsEqual(draft.utf8) == true
        }
        guard previous.isEmpty || matches(previous) else { return false }
        if previous.utf8.elementsEqual(text.utf8) { return watch.active && stillFocused(expected) }
        let change = DraftChange(start: start, from: previous, to: text)

        watch.writing = true
        var destination = expected
        var selectedSuffix = false
        defer {
            // If the editor refused a replacement, avoid leaving our temporary
            // selection highlighted. Never move a cursor the user has moved.
            if selectedSuffix, watch.active, let caret = expected.selection,
               stillFocused(destination), matches(previous), stillFocused(destination) {
                _ = rangeAccess.select(field, caret)
            }
            watch.writing = false
        }
        if change.range.length > 0 {
            destination.selection = change.range
            guard watch.active, stillFocused(expected),
                  rangeAccess.select(field, change.range) == .success else { return false }
            selectedSuffix = true
            guard stillFocused(destination),
                  let selected = readSelection(field),
                  selected.utf16.elementsEqual(previous.utf16.suffix(change.range.length))
            else { return false }
        }
        guard watch.active, stillFocused(destination) else { return false }
        let status = writeSelection(field, change.replacement)
        if status == .cannotComplete {
            // A timed-out write may still be pending. Leave its range alone.
            selectedSuffix = false
            return false
        }
        if previous.isEmpty && (status == .attributeUnsupported || status == .notImplemented) {
            // Nothing was written. Fall back to the normal finish-only path.
            watch.draft = nil
            return true
        }
        guard status == .success, watch.active else { return false }
        watch.hasWritten = true
        watch.draft = text
        guard stillFocused(watch.expected), matches(text), watch.active else { return false }
        selectedSuffix = false
        return true
    }

    // Voice edits need the user's original selection. Live input only reads
    // back Seacadence's own text and never starts with a selection.
    func selectedText(in target: Target?) -> String? {
        guard let target, let range = target.selection,
              range.location >= 0, range.location != NSNotFound, (1...4_000).contains(range.length),
              stillFocused(target),
              let text = readSelection(target.field), text.utf16.count == range.length,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              stillFocused(target) else { return nil }
        return text
    }

    private static func getSelection(_ field: AXUIElement) -> String? {
        try? attribute(field, kAXSelectedTextAttribute) as? String
    }

    func insert(_ text: String, into target: Target?, method: InsertionMethod = .automatic,
                onUnread: (@MainActor () -> Void)? = nil) -> Bool {
        if let watch = currentWatch, let draft = watch.draft, !draft.isEmpty {
            // Once text is in the field a second insertion would duplicate it.
            guard target == watch.original,
                  case .direct = InsertionPlan.choose(for: text, kind: .native, method: method) else { return false }
            return revise(watch, from: draft, to: text)
        }
        guard let target, stillFocused(target) else { return false }
        switch InsertionPlan.choose(for: text, kind: target.kind, method: method) {
        case .copy: return false
        case .typing: return sendTyping(text, target.pid)
        case .paste: return paste(text, into: target, onUnread: onUnread)
        case .direct(let allowPaste):
            switch writeSelection(target.field, text) {
            case .success: return true
            case .attributeUnsupported, .notImplemented:
                return allowPaste && paste(text, into: target, onUnread: onUnread)
            default:
                // A timeout can mean the editor applied the change but did not respond.
                return false
            }
        }
    }

    func copy(_ text: String) {
        pendingRestore = nil
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        pasteboard.setString(text, forType: .string)
    }

    private static func setSelection(_ field: AXUIElement, _ text: String) -> AXError {
        let key = kAXSelectedTextAttribute as CFString
        var writable = DarwinBoolean(false)
        let result = AXUIElementIsAttributeSettable(field, key, &writable)
        guard result == .success else { return result }
        guard writable.boolValue else { return .attributeUnsupported }
        return AXUIElementSetAttributeValue(field, key, text as CFString)
    }

    private static func postPaste(to pid: pid_t) -> Bool {
        postKey(CGKeyCode(kVK_ANSI_V), flags: .maskCommand, to: pid)
    }

    private static func postBackspace(to pid: pid_t) -> Bool {
        postKey(CGKeyCode(kVK_Delete), flags: [], to: pid)
    }

    private static func postKey(_ key: CGKeyCode, flags: CGEventFlags, to pid: pid_t) -> Bool {
        guard CGPreflightPostEventAccess(),
              let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
        else { return false }
        for event in [down, up] {
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: HotKey.insertionMarker)
        }
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }

    private func paste(_ text: String, into target: Target, onUnread: (@MainActor () -> Void)?,
                       consumed: (@MainActor @Sendable (Bool) -> Void)? = nil) -> Bool {
        let initialChange = pasteboard.changeCount
        guard pendingRestore?.change != initialChange,
              let items = snapshot(), stillFocused(target),
              pasteboard.changeCount == initialChange else { return false }

        let temporary = NSPasteboardItem()
        let earliestRestore = DispatchTime.now() + .milliseconds(500)
        let provider = PasteProvider(text) { [weak self] id in
            if let consumed {
                // A stream needs to release the clipboard before its next
                // fragment. Coalesce newer hypotheses until this one is read.
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self] in
                    guard let self, let pending = self.pendingRestore, pending.provider.id == id else {
                        consumed(false)
                        return
                    }
                    let unchanged = self.pasteboard.changeCount == pending.change
                    self.restoreIfCurrent(id)
                    consumed(unchanged)
                }
                return
            }
            // A pasteboard reader asked for text. It may have been a clipboard
            // manager. Keep a short grace period for the destination to read too.
            let deadline = max(earliestRestore, .now() + .milliseconds(180))
            DispatchQueue.main.asyncAfter(deadline: deadline) { [weak self] in
                self?.restoreIfCurrent(id)
            }
        }
        guard temporary.setDataProvider(provider, forTypes: [.string]),
              temporary.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
        else { return false }

        let change = pasteboard.prepareForNewContents(with: .currentHostOnly)
        pendingRestore = (change, items, provider)
        guard pasteboard.writeObjects([temporary]), stillFocused(target),
              pasteboard.changeCount == change, sendPaste(target.pid) else {
            restoreClipboardIfNeeded()
            return false
        }

        // Bound clipboard exposure even if the app ignores the paste entirely.
        let id = provider.id
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(1500)) { [self] in
            guard let provider = pendingRestore?.provider, provider.id == id else {
                consumed?(false)
                return
            }
            restoreClipboardIfNeeded()
            consumed?(false)
            if !provider.wasRead { onUnread?() }
        }
        return true
    }

    private func restoreIfCurrent(_ id: UUID) {
        guard pendingRestore?.provider.id == id else { return }
        restoreClipboardIfNeeded()
    }

    private func snapshot() -> [NSPasteboardItem]? {
        if #available(macOS 15.4, *), pasteboard.accessBehavior == .alwaysDeny { return nil }
        guard let originals = pasteboard.pasteboardItems else { return nil }
        var copies: [NSPasteboardItem] = []
        for original in originals {
            let item = NSPasteboardItem()
            guard !original.types.isEmpty,
                  !original.types.contains(.init("org.nspasteboard.ConcealedType")) else { return nil }
            for type in original.types {
                guard let data = original.data(forType: type),
                      item.setData(data, forType: type) else { return nil }
            }
            copies.append(item)
        }
        return copies
    }

    func restoreClipboardIfNeeded() {
        guard let restore = pendingRestore else { return }
        pendingRestore = nil
        guard pasteboard.changeCount == restore.change else { return }
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        if !restore.items.isEmpty { pasteboard.writeObjects(restore.items) }
    }
}

private final class PasteProvider: NSObject, NSPasteboardItemDataProvider {
    let id = UUID()
    private let text: String
    private let requested: @Sendable (UUID) -> Void
    private let read = OSAllocatedUnfairLock(initialState: false)
    var wasRead: Bool { read.withLock { $0 } }

    init(_ text: String, requested: @escaping @Sendable (UUID) -> Void) {
        self.text = text
        self.requested = requested
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        guard type == .string, item.setString(text, forType: type) else { return }
        read.withLock { $0 = true }
        requested(id)
    }
}

extension TextInsertion {
    private static func readFocus(reusing hints: EditorTraits?) -> Target? {
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
              let frontmost = NSWorkspace.shared.frontmostApplication,
              frontmost.processIdentifier != getpid() else { return nil }
        let pid = frontmost.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        do {
            guard let window = try element(app, kAXFocusedWindowAttribute),
                  let field = try element(app, kAXFocusedUIElementAttribute) else { return nil }
            AXUIElementSetMessagingTimeout(field, 0.1)
            var owner: pid_t = 0
            guard AXUIElementGetPid(field, &owner) == .success, owner == pid,
                  try element(field, kAXWindowAttribute) == window,
                  let role = try attribute(field, kAXRoleAttribute) as? String,
                  try accepts(
                    role: role,
                    subrole: attribute(field, kAXSubroleAttribute) as? String,
                    enabled: attribute(field, kAXEnabledAttribute) as? Bool,
                    editable: attribute(field, "AXEditable") as? Bool,
                    protected: attribute(field, "AXProtectedContent") as? Bool
                  ) else { return nil }

            var selection: NSRange?
            if let value = try attribute(field, kAXSelectedTextRangeAttribute) {
                var range = CFRange()
                guard CFGetTypeID(value) == AXValueGetTypeID(),
                      AXValueGetValue(value as! AXValue, .cfRange, &range),
                      range.location >= 0, range.location != NSNotFound, range.length >= 0,
                      range.length <= Int.max - range.location else { return nil }
                selection = NSRange(location: range.location, length: range.length)
            }
            let traits = hints ?? editorTraits(field: field, window: window, role: role, electron: isElectron(frontmost))
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  !IsSecureEventInputEnabled() else { return nil }
            return Target(pid: pid, window: window, field: field, selection: selection,
                          bundleIdentifier: frontmost.bundleIdentifier, role: role, traits: traits)
        } catch {
            return nil
        }
    }

    private static func isElectron(_ app: NSRunningApplication) -> Bool {
        guard let path = app.bundleURL?.appending(path: "Contents/Frameworks/Electron Framework.framework") else {
            return false
        }
        return FileManager.default.fileExists(atPath: path.path)
    }

    private static func editorTraits(field: AXUIElement, window: AXUIElement, role: String,
                                     electron: Bool) -> EditorTraits {
        var traits = EditorTraits(electron: electron)
        var node = field
        // Structural hints are optional. Never request AXValue, labels, titles or
        // document contents. Bound traversal even for malformed accessibility trees.
        let keys = [kAXRoleAttribute, "AXDOMClassList", kAXParentAttribute] as CFArray
        let deadline = ContinuousClock.now + .milliseconds(25)
        defer { AXUIElementSetMessagingTimeout(field, 0.1) }
        for depth in 0..<7 {
            guard ContinuousClock.now < deadline else { break }
            AXUIElementSetMessagingTimeout(node, 0.02)
            var result: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(node, keys, [], &result) == .success,
                  let values = result as? [AnyObject], values.count == 3 else { break }
            let nodeRole = depth == 0 ? role : values[0] as? String
            traits.inspect(role: nodeRole, classes: values[1] as? [String] ?? [])
            if traits.terminal || nodeRole == "AXWebArea" { break }
            guard CFGetTypeID(values[2]) == AXUIElementGetTypeID() else { break }
            let parent = values[2] as! AXUIElement
            if parent == node || parent == window { break }
            node = parent
        }
        return traits
    }

    static func accepts(
        role: String, subrole: String?, enabled: Bool?, editable: Bool?, protected: Bool?
    ) -> Bool {
        guard subrole != kAXSecureTextFieldSubrole, protected != true,
              enabled != false, editable != false else { return false }
        switch role {
        case kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole:
            return true
        case kAXGroupRole, "AXWebArea":
            return editable == true
        default:
            return false
        }
    }

    private static func element(_ source: AXUIElement, _ key: String) throws -> AXUIElement? {
        guard let value = try attribute(source, key),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private enum FocusError: Error { case unavailable }

    private static func attribute(_ source: AXUIElement, _ key: String) throws -> CFTypeRef? {
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(source, key as CFString, &value) {
        case .success: return value
        case .noValue, .attributeUnsupported: return nil
        default: throw FocusError.unavailable
        }
    }
}

/// AX delivers events only on the main run loop. Look up the observer by identity
/// without leaving a pointer to a potentially released Swift object in its context.
@MainActor
private final class AXFocusEvents {
    private static let live = NSHashTable<AXFocusEvents>.weakObjects()
    private let observer: AXObserver
    private let changed: @MainActor (TextInsertion.Change) -> Void
    private(set) var observesFocus = true

    init?(_ target: TextInsertion.Target, changed: @escaping @MainActor (TextInsertion.Change) -> Void) {
        var owner: pid_t = 0
        guard target.pid > 0, target.pid != getpid(),
              AXUIElementGetPid(target.field, &owner) == .success, owner == target.pid else { return nil }
        var result: AXObserver?
        let status = AXObserverCreate(target.pid, { observer, _, notification, _ in
            let id = ObjectIdentifier(observer)
            let selection = notification as String == kAXSelectedTextChangedNotification
            MainActor.assumeIsolated {
                AXFocusEvents.live.allObjects.first { ObjectIdentifier($0.observer) == id }?
                    .changed(selection ? .selection : .focus)
            }
        }, &result)
        guard status == .success, let observer = result else {
            changed(.focus)
            return nil
        }
        self.observer = observer
        self.changed = changed

        let application = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(application, 0.1)
        let subscriptions = [
            (application, kAXFocusedUIElementChangedNotification),
            (application, kAXFocusedWindowChangedNotification),
            (target.field, kAXSelectedTextChangedNotification)
        ]
        var subscribed = false
        for (element, notification) in subscriptions {
            switch AXObserverAddNotification(observer, element, notification as CFString, nil) {
            case .success:
                subscribed = true
            case .notificationUnsupported, .notImplemented:
                // Some editors support only a subset. Keep the final focus check for all of them.
                if notification != kAXSelectedTextChangedNotification { observesFocus = false }
                continue
            default:
                changed(.focus)
                return nil
            }
        }
        guard subscribed else { return nil }
        Self.live.add(self)
        // Releasing the AXObserver automatically detaches its run loop source.
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }
}
