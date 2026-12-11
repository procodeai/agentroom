import Foundation

/// Follows a growing `messages.jsonl`: each `poll()` returns the complete lines added since the
/// last poll. A half-written last line stays unread until its newline arrives. If the file is
/// replaced or truncated, the next poll starts over and says so (`reset`).
public final class RoomTailer {
    public struct Batch: Sendable {
        public var messages: [RoomMessage]
        /// True when the file was replaced or truncated: `messages` is then the whole file.
        public var reset: Bool
        public var skippedLines: Int
    }

    public let url: URL
    public private(set) var offset: UInt64 = 0
    private var inode: UInt64?

    /// With `startAtEnd`, the first poll returns only lines written after this init.
    public init(url: URL, startAtEnd: Bool = false) {
        self.url = url
        if startAtEnd, let (ino, size) = Self.stat(url) {
            inode = ino
            offset = Self.lastCompleteLineEnd(url: url, size: size)
        }
    }

    public func poll() -> Batch {
        guard let (ino, size) = Self.stat(url) else {
            // File gone: start over when it comes back.
            let wasTracking = inode != nil
            inode = nil
            offset = 0
            return Batch(messages: [], reset: wasTracking, skippedLines: 0)
        }
        var reset = false
        if let known = inode, known != ino { reset = true }
        if size < offset { reset = true }
        if reset { offset = 0 }
        inode = ino
        guard size > offset else { return Batch(messages: [], reset: reset, skippedLines: 0) }

        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return Batch(messages: [], reset: reset, skippedLines: 0)
        }
        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: offset)
        } catch {
            return Batch(messages: [], reset: reset, skippedLines: 0)
        }
        let data = (try? handle.readToEnd()) ?? Data()
        guard let lastNL = data.lastIndex(of: UInt8(ascii: "\n")) else {
            return Batch(messages: [], reset: reset, skippedLines: 0)
        }
        let complete = data[data.startIndex...lastNL]
        offset += UInt64(complete.count)
        let parsed = RoomMessage.parseLines(Data(complete))
        return Batch(messages: parsed.messages, reset: reset, skippedLines: parsed.skipped)
    }

    static func stat(_ url: URL) -> (UInt64, UInt64)? {
        var st = Darwin.stat()
        guard fstatat(AT_FDCWD, url.path, &st, 0) == 0 else { return nil }
        return (UInt64(st.st_ino), UInt64(max(0, st.st_size)))
    }

    /// The offset just after the last `\n` (so a line still being written is read when it completes).
    static func lastCompleteLineEnd(url: URL, size: UInt64) -> UInt64 {
        guard size > 0, let handle = try? FileHandle(forReadingFrom: url) else { return 0 }
        defer { try? handle.close() }
        let window: UInt64 = min(size, 1 << 20)
        try? handle.seek(toOffset: size - window)
        guard let data = try? handle.read(upToCount: Int(window)) else { return size }
        if let lastNL = data.lastIndex(of: UInt8(ascii: "\n")) {
            return size - window + UInt64(lastNL - data.startIndex) + 1
        }
        return size - window
    }
}

/// Calls `handler` (on a private queue) soon after a file changes: a DispatchSource on the file,
/// re-armed when the file is replaced, plus a slow poll as a backstop. Also fires when the file
/// first appears.
public final class FileWatcher: @unchecked Sendable {
    private let url: URL
    private let queue = DispatchQueue(label: "agentroom.filewatcher")
    private let handler: @Sendable () -> Void
    private let pollInterval: TimeInterval
    // Touched only on `queue`.
    private var source: DispatchSourceFileSystemObject?
    private var timer: DispatchSourceTimer?
    private var lastSignature: (UInt64, UInt64, Int)?
    private var stopped = false

    public init(url: URL, pollInterval: TimeInterval = 1.0, handler: @escaping @Sendable () -> Void) {
        self.url = url
        self.pollInterval = pollInterval
        self.handler = handler
    }

    public func start() {
        queue.async { [self] in
            arm()
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + pollInterval, repeating: pollInterval, leeway: .milliseconds(100))
            t.setEventHandler { [weak self] in self?.backstop() }
            t.resume()
            timer = t
        }
    }

    public func stop() {
        queue.async { [self] in
            stopped = true
            source?.cancel(); source = nil
            timer?.cancel(); timer = nil
        }
    }

    private func signature() -> (UInt64, UInt64, Int)? {
        var st = Darwin.stat()
        guard fstatat(AT_FDCWD, url.path, &st, 0) == 0 else { return nil }
        return (UInt64(st.st_ino), UInt64(max(0, st.st_size)), st.st_mtimespec.tv_nsec)
    }

    private func arm() {
        source?.cancel()
        source = nil
        guard !stopped else { return }
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return } // Not there yet: the backstop poll notices when it appears.
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename, .revoke], queue: queue)
        src.setEventHandler { [weak self, weak src] in
            guard let self, let src else { return }
            let events = src.data
            if events.contains(.delete) || events.contains(.rename) || events.contains(.revoke) {
                self.arm()
            }
            self.lastSignature = self.signature()
            self.handler()
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
        lastSignature = signature()
    }

    private func backstop() {
        guard !stopped else { return }
        let sig = signature()
        let changed: Bool
        switch (sig, lastSignature) {
        case (nil, nil): changed = false
        case let (a?, b?): changed = a.0 != b.0 || a.1 != b.1 || a.2 != b.2
        default: changed = true
        }
        if changed {
            if source == nil || sig?.0 != lastSignature?.0 { arm() }
            lastSignature = sig
            handler()
        }
    }
}
