import Foundation
import SwiftData

/// Data access for focus sessions
@MainActor
public protocol FocusSessionRepository: AnyObject {
    func activeSession() throws -> FocusSessionState?
    /// Saves the in-progress session (updates it if it exists)
    func save(_ state: FocusSessionState) throws
    func finish(_ state: FocusSessionState, endedAt: Date, reason: FocusEndReason) throws
    /// Finished sessions that overlap the interval
    func records(in interval: DateInterval) throws -> [FocusRecord]
}

@MainActor
public final class InMemoryFocusSessionRepository: FocusSessionRepository {
    public private(set) var active: FocusSessionState?
    public private(set) var finished: [FocusRecord] = []

    public init(active: FocusSessionState? = nil, finished: [FocusRecord] = []) {
        self.active = active
        self.finished = finished
    }

    public func activeSession() throws -> FocusSessionState? { active }

    public func save(_ state: FocusSessionState) throws { active = state }

    public func finish(_ state: FocusSessionState, endedAt: Date, reason: FocusEndReason) throws {
        active = nil
        finished.append(FocusRecord(
            id: state.id, taskID: state.taskID, taskTitle: state.taskTitle,
            startedAt: state.startedAt, endedAt: endedAt,
            focusedSeconds: Int(state.elapsed(at: endedAt)), reason: reason
        ))
    }

    public func records(in interval: DateInterval) throws -> [FocusRecord] {
        finished.filter { $0.startedAt < interval.end && $0.endedAt > interval.start }
    }

    /// Tests: another device changed the store (`nil` ends the active session there)
    func simulateRemote(active state: FocusSessionState?, endedAt: Date = .now) {
        if state == nil, let previous = active {
            finished.append(FocusRecord(
                id: previous.id, taskID: previous.taskID, taskTitle: previous.taskTitle,
                startedAt: previous.startedAt, endedAt: endedAt,
                focusedSeconds: Int(previous.elapsed(at: endedAt)), reason: .completed))
        }
        active = state
    }
}

@MainActor
public final class SwiftDataFocusSessionRepository: FocusSessionRepository {
    private let tasks: SwiftDataTaskRepository
    private var context: ModelContext { tasks.context }

    public init(tasks: SwiftDataTaskRepository) {
        self.tasks = tasks
    }

    public func activeSession() throws -> FocusSessionState? {
        let descriptor = FetchDescriptor<FocusSession>(predicate: #Predicate { $0.endedAt == nil })
        let open = try context.fetch(descriptor)
        guard let session = Self.newestFirst(open).first else { return nil }
        if open.count > 1 { try closeConcurrent(open, keeping: session) }
        guard let taskID = session.task?.id else {
            // The task being focused was deleted: this session can't be recovered, so end it as abandoned rather than leave it dangling forever
            session.endedAt = session.pausedAt ?? .now
            session.endReasonRaw = FocusEndReason.abandoned.rawValue
            try context.save()
            return nil
        }
        return FocusSessionState(
            id: session.id, taskID: taskID, taskTitle: session.task?.title ?? session.taskTitle,
            startedAt: session.startedAt, plannedSeconds: session.plannedSeconds,
            pausedSeconds: session.pausedSeconds, pausedAt: session.pausedAt, deviceID: session.deviceID
        )
    }

    /// Newest first, ties broken by ID, so every device picks the same survivor
    private static func newestFirst(_ sessions: [FocusSession]) -> [FocusSession] {
        sessions.sorted { ($0.startedAt, $0.id.uuidString) > ($1.startedAt, $1.id.uuidString) }
    }

    /// Two devices started focusing while offline and sync brought both in: keep the newest, end the others as
    /// abandoned at the moment it started. Every device computes the same values, so the writes converge.
    private func closeConcurrent(_ open: [FocusSession], keeping survivor: FocusSession) throws {
        for stale in open where stale.id != survivor.id {
            let endedAt = max(survivor.startedAt, stale.startedAt)
            if let pausedAt = stale.pausedAt, pausedAt < endedAt {
                stale.pausedSeconds += Int(endedAt.timeIntervalSince(pausedAt))
            }
            stale.pausedAt = nil
            stale.endedAt = endedAt
            stale.endReasonRaw = FocusEndReason.abandoned.rawValue
            // Its task is no longer being focused on; a goal's status never follows a single session
            if let task = stale.task, task.id != survivor.task?.id,
               task.kindRaw != TaskKind.goal.rawValue, task.statusRaw == TaskStatus.inProgress.rawValue {
                task.statusRaw = TaskStatus.todo.rawValue
            }
        }
        try context.save()
    }

    public func save(_ state: FocusSessionState) throws {
        let session: FocusSession
        if let existing = try fetch(id: state.id) {
            session = existing
        } else {
            session = FocusSession(id: state.id, task: try tasks.item(id: state.taskID),
                                   taskTitle: state.taskTitle, startedAt: state.startedAt,
                                   plannedSeconds: state.plannedSeconds)
            // The owner is fixed at creation: pausing or extending from another device doesn't take it over
            session.deviceID = state.deviceID
            context.insert(session)
        }
        session.taskTitle = state.taskTitle
        session.plannedSeconds = state.plannedSeconds
        session.pausedSeconds = state.pausedSeconds
        session.pausedAt = state.pausedAt
        try context.save()
    }

    public func finish(_ state: FocusSessionState, endedAt: Date, reason: FocusEndReason) throws {
        try save(state)
        guard let session = try fetch(id: state.id) else { return }
        // Ended while paused: count this pause toward the total paused duration
        if let pausedAt = state.pausedAt {
            session.pausedSeconds += Int(endedAt.timeIntervalSince(pausedAt))
            session.pausedAt = nil
        }
        session.endedAt = endedAt
        session.endReasonRaw = reason.rawValue
        try context.save()
    }

    public func records(in interval: DateInterval) throws -> [FocusRecord] {
        let upper = interval.end
        let lower = interval.start
        let descriptor = FetchDescriptor<FocusSession>(
            predicate: #Predicate { session in
                session.startedAt < upper && session.endedAt != nil
            },
            sortBy: [SortDescriptor(\.startedAt)]
        )
        return try context.fetch(descriptor).compactMap { session in
            guard let endedAt = session.endedAt, endedAt > lower else { return nil }
            let focused = endedAt.timeIntervalSince(session.startedAt) - TimeInterval(session.pausedSeconds)
            return FocusRecord(
                id: session.id, taskID: session.task?.id,
                taskTitle: session.task?.title ?? session.taskTitle,
                startedAt: session.startedAt, endedAt: endedAt,
                focusedSeconds: max(Int(focused), 0),
                reason: FocusEndReason(rawValue: session.endReasonRaw ?? "") ?? .completed
            )
        }
    }

    private func fetch(id: UUID) throws -> FocusSession? {
        var descriptor = FetchDescriptor<FocusSession>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }
}
