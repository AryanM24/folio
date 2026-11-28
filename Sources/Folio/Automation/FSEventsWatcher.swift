import CoreServices
import Foundation

/// Reports files created, renamed into, or changed anywhere under some folders, subfolders
/// included, using one FSEvents stream. `FolderWatcher` covers a single level with kqueue;
/// rules need recursion, which FSEvents gives without a descriptor per folder.
///
/// Events arrive on a private queue, are batched by FSEvents' one-second latency, and are
/// handed to `onChange` on the main actor as file URLs.
nonisolated final class FSEventsWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "app.folio.fsevents", qos: .utility)
    private let onChange: @MainActor ([URL]) -> Void

    init?(_ folders: [URL], latency: TimeInterval = 1, onChange: @escaping @MainActor ([URL]) -> Void) {
        self.onChange = onChange
        guard !folders.isEmpty else { return nil }
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        let callback: FSEventStreamCallback = { _, info, count, paths, eventFlags, _ in
            guard let info else { return }
            let watcher = Unmanaged<FSEventsWatcher>.fromOpaque(info).takeUnretainedValue()
            let all = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            let wanted = FSEventStreamEventFlags(
                kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemModified)
            var urls: [URL] = []
            for i in 0..<min(count, all.count) {
                let flag = eventFlags[i]
                guard flag & wanted != 0, flag & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile) != 0 else { continue }
                urls.append(URL(fileURLWithPath: all[i]))
            }
            guard !urls.isEmpty else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { watcher.onChange(urls) } }
        }
        guard
            let stream = FSEventStreamCreate(
                nil, callback, &context, folders.map(\.path) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency,
                flags)
        else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    func cancel() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    deinit {
        // The callback holds an unretained pointer; the stream must be gone first.
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}
