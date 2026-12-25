import Darwin
import Synchronization

/// Counts heap allocations and frees made by the current thread, through libmalloc's logging hook.
enum AllocationCounter {
    private typealias Logger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
    private static let events = Atomic<Int>(0)
    private static let thread = Atomic<UInt>(0)
    private static let lock = Mutex(())

    static func count(_ body: () -> Void) -> Int {
        lock.withLock { _ in
            // The first run loads lazily initialised code and metadata; only the second is counted.
            body()
            let hook = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger")!
                .assumingMemoryBound(to: Logger?.self)
            let previous = hook.pointee
            thread.store(UInt(bitPattern: pthread_self()), ordering: .relaxed)
            events.store(0, ordering: .relaxed)
            hook.pointee = { _, _, _, _, _, _ in
                if UInt(bitPattern: pthread_self()) == AllocationCounter.thread.load(ordering: .relaxed) {
                    AllocationCounter.events.wrappingAdd(1, ordering: .relaxed)
                }
            }
            body()
            hook.pointee = previous
            return events.load(ordering: .relaxed)
        }
    }
}
