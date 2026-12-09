/// Waits for `duration`, or throws `CancellationError` once the task is cancelled: `Task.sleep(for:)`, for every
/// module of the project.
///
/// One plain function in one module, on `Task.sleep(nanoseconds:)`, which the runtime library holds. Not
/// `Task.sleep(for:)`, which each module compiles a copy of, and never an async closure as a default argument:
/// copies of either can disagree on the size of their async frame, and when macOS's linker pairs one copy's code with
/// another's size, the task allocator aborts ("freed pointer was not the last allocation"; swiftlang/swift#86204 and
/// #92017). CI's macOS tests did, in the host's idle countdown.
public func cancellableSleep(for duration: Duration) async throws {
    try await Task.sleep(nanoseconds: wholeNanoseconds(in: duration))
}

/// `duration` in whole nanoseconds: 0 for a duration that is not positive, `UInt64.max` for one too long to count.
func wholeNanoseconds(in duration: Duration) -> UInt64 {
    let (seconds, attoseconds) = duration.components
    guard seconds > 0 || (seconds == 0 && attoseconds > 0) else { return 0 }
    let (whole, overflow) = UInt64(seconds).multipliedReportingOverflow(by: 1_000_000_000)
    guard !overflow else { return .max }
    let (total, overflowAgain) = whole.addingReportingOverflow(UInt64(max(0, attoseconds)) / 1_000_000_000)
    return overflowAgain ? .max : total
}
