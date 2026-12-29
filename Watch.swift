import Foundation

/// Carry status changes to a single, short-lived widget instance without polling
/// over HTTP. Only the initial widget request opens a refresh window. No activity
/// keeps the helper connected beyond the host's ordinary one-minute refresh.
final class StatusWatch: @unchecked Sendable {
    private let gate = NSCondition()
    private var last: [String] = []
    private var version = 0
    private var deadline: Date = .distantPast
    private var generation = 0
    private var waitingFor: Int?

    var watching: Bool {
        gate.lock()
        defer { gate.unlock() }
        return waitingFor != nil
    }

    func publish(_ status: [String:String]) {
        let fields = ["title","value","detail"].map { status[$0] ?? "" }
        gate.lock()
        defer { gate.unlock() }
        guard last != fields else { return }
        last = fields
        version &+= 1
        gate.broadcast()
    }

    /// Called only from a worker queue. The main run loop must always be free
    /// to service a start, stop, menu action or schedule boundary.
    func wait(after marker: String) {
        gate.lock()
        defer { gate.unlock() }
        let parts = marker.split(separator: ".")
        guard parts.count == 2, let current = Int(parts[0]), current == generation,
              let value = Int(parts[1]), waitingFor != current else { return }
        waitingFor = current
        defer { if waitingFor == current { waitingFor = nil } }
        while generation == current && value == version && deadline > Date() {
            if !gate.wait(until: deadline) { break }
        }
    }

    func next(_ marker: String) -> String {
        gate.lock()
        defer { gate.unlock() }
        if marker == "new" {
            // A host reload can replace a live widget before its old socket
            // has gone away. The replacement always owns the next update.
            generation &+= 1
            deadline = Date().addingTimeInterval(59.8)
            gate.broadcast()
        } else if !marker.hasPrefix("\(generation).") { return "" }
        guard deadline.timeIntervalSinceNow > 0.1, waitingFor != generation else { return "" }
        return "\(generation).\(version)"
    }
}
