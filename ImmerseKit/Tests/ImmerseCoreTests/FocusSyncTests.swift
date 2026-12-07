import Foundation
import SwiftData
import Testing
@testable import ImmerseCore

/// Focus sessions shared between devices through the synced store
@MainActor
struct FocusSyncTests {
    let clock = FakeClock()
    let sessions = InMemoryFocusSessionRepository()
    let notifier = RecordingNotifier()
    let dnd = FakeDoNotDisturb()
    let taskStore: TaskStore
    let task: TaskSnapshot

    init() {
        taskStore = TaskStore(repository: InMemoryTaskRepository())
        task = taskStore.create(TaskSnapshot(title: "写周报", start: clock.now,
                                             end: clock.now.addingTimeInterval(3600), isAllDay: false))
    }

    private func engine(device: String) -> FocusEngine {
        let clock = self.clock
        return FocusEngine(taskStore: taskStore, repository: sessions, notifier: notifier, dnd: dnd,
                           clock: { clock.now }, progressMilestones: { [50] }, deviceID: device)
    }

    private func settle() async {
        for _ in 0..<5 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(20))
    }

    private func remoteSession(minutes: Int = 30, device: String = "mac") -> FocusSessionState {
        FocusSessionState(taskID: task.id, taskTitle: task.title, startedAt: clock.now,
                          plannedSeconds: minutes * 60, deviceID: device)
    }

    @Test func 本机开始的专注记下设备() async {
        let engine = engine(device: "iphone")
        engine.start(task)
        await settle()
        #expect(engine.session?.deviceID == "iphone")
        #expect(!engine.isRemoteSession)
        #expect(notifier.backups.count == 1)
    }

    @Test func 其他设备开始的专注只显示不提醒() async {
        let engine = engine(device: "iphone")
        sessions.simulateRemote(active: remoteSession())
        engine.syncWithStore()
        await settle()

        #expect(engine.phase == .running)
        #expect(engine.isRemoteSession)
        #expect(notifier.backups.isEmpty)
        #expect(notifier.progress.isEmpty)
        #expect(dnd.log.isEmpty)

        // Time runs out: the owner rings, this device only shows it
        clock.advance(minutes: 31)
        engine.tick()
        await settle()
        #expect(engine.phase == .timeUp)
        #expect(notifier.timeUps.isEmpty)
    }

    @Test func 其他设备结束后本机回到空闲() async {
        let engine = engine(device: "iphone")
        sessions.simulateRemote(active: remoteSession())
        engine.syncWithStore()

        clock.advance(minutes: 10)
        sessions.simulateRemote(active: nil, endedAt: clock.now)
        let revision = engine.recordsRevision
        engine.syncWithStore()

        #expect(engine.phase == .idle)
        #expect(engine.session == nil)
        #expect(engine.recordsRevision > revision)
    }

    @Test func 其他设备暂停或延长时本机跟着变() {
        let engine = engine(device: "iphone")
        var state = remoteSession()
        sessions.simulateRemote(active: state)
        engine.syncWithStore()

        clock.advance(minutes: 5)
        state.pausedAt = clock.now
        sessions.simulateRemote(active: state)
        engine.syncWithStore()
        #expect(engine.phase == .paused)

        clock.advance(minutes: 5)
        state.pausedSeconds = 300
        state.pausedAt = nil
        state.plannedSeconds += FocusEngine.extensionSeconds
        sessions.simulateRemote(active: state)
        engine.syncWithStore()
        #expect(engine.phase == .running)
        #expect(engine.remaining == TimeInterval(45 * 60 - 5 * 60))
    }

    @Test func 在本机暂停他机专注后由发起设备重排提醒() async {
        let mac = engine(device: "mac")
        mac.start(task)
        let backupsAfterStart = notifier.backups.count

        // The phone pauses it; the Mac picks the change up and drops its pending reminders
        var state = sessions.active!
        clock.advance(minutes: 5)
        state.pausedAt = clock.now
        sessions.simulateRemote(active: state)
        mac.syncWithStore()
        #expect(mac.phase == .paused)
        #expect(notifier.progress.isEmpty)

        // Resumed on the phone: the Mac, as owner, schedules the end-of-session reminder again
        clock.advance(minutes: 2)
        state.pausedSeconds = 120
        state.pausedAt = nil
        sessions.simulateRemote(active: state)
        mac.syncWithStore()
        #expect(mac.phase == .running)
        #expect(notifier.backups.count == backupsAfterStart + 1)
    }

    @Test func 与存储一致时不做任何事() {
        let engine = engine(device: "iphone")
        engine.start(task)
        let backups = notifier.backups.count
        let revision = engine.recordsRevision
        engine.syncWithStore()
        #expect(notifier.backups.count == backups)
        #expect(engine.recordsRevision == revision)
    }
}

/// Two devices that started focusing while offline: the store keeps one
@MainActor
struct ConcurrentFocusSessionTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let container: ModelContainer
    private let tasks: SwiftDataTaskRepository
    private let repository: SwiftDataFocusSessionRepository

    init() throws {
        container = try PersistenceController.makeContainer(inMemory: true, url: nil, cloudKitContainer: nil)
        tasks = SwiftDataTaskRepository(container: container, calendar: .app)
        repository = SwiftDataFocusSessionRepository(tasks: tasks)
    }

    private func insertSession(title: String, startedAt: Date, device: String) throws -> FocusSession {
        var snapshot = TaskSnapshot(title: title, start: startedAt, isAllDay: false)
        snapshot.status = .inProgress
        try tasks.insert([snapshot])
        let item = try tasks.item(id: snapshot.id)
        let session = FocusSession(id: UUID(), task: item, taskTitle: title, startedAt: startedAt, plannedSeconds: 1800)
        session.deviceID = device
        container.mainContext.insert(session)
        try container.mainContext.save()
        return session
    }

    @Test func 保留最晚开始的并结束其余() throws {
        let older = try insertSession(title: "Mac 上的", startedAt: start, device: "mac")
        let newer = try insertSession(title: "手机上的", startedAt: start.addingTimeInterval(600), device: "iphone")

        let active = try repository.activeSession()
        #expect(active?.id == newer.id)
        #expect(active?.deviceID == "iphone")
        #expect(older.endedAt == newer.startedAt)
        #expect(older.endReasonRaw == FocusEndReason.abandoned.rawValue)
        // Its focus time still counts, and its task is no longer in progress
        let records = try repository.records(in: DateInterval(start: start, duration: 3600))
        #expect(records.map(\.focusedSeconds) == [600])
        #expect(older.task?.statusRaw == TaskStatus.todo.rawValue)
        #expect(newer.task?.statusRaw == TaskStatus.inProgress.rawValue)
    }

    @Test func 被结束的专注扣除暂停时长() throws {
        let older = try insertSession(title: "Mac 上的", startedAt: start, device: "mac")
        older.pausedAt = start.addingTimeInterval(300)
        _ = try insertSession(title: "手机上的", startedAt: start.addingTimeInterval(900), device: "iphone")

        _ = try repository.activeSession()
        #expect(older.pausedAt == nil)
        #expect(older.pausedSeconds == 600)
    }
}
