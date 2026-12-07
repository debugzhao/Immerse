import CloudKit
import CoreData
import Foundation
import Observation
import OSLog

/// What the settings screen shows about iCloud sync: whether it can run, when it last finished, and why it stopped.
/// Without a configured container (no entitlement yet) it never touches CloudKit, which would crash.
@MainActor
@Observable
public final class CloudSyncStatus {
    public enum State: Equatable {
        /// Sync isn't configured in this build: data stays on this device
        case off
        case checking
        case available
        case noAccount
        case restricted
        case temporarilyUnavailable
    }

    public private(set) var state: State
    public private(set) var lastSync: Date?
    /// The latest failed sync, in words the user can act on
    public private(set) var lastError: String?

    @ObservationIgnored private let containerID: String?
    @ObservationIgnored private let notificationCenter: NotificationCenter
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private let logger = Logger(subsystem: "com.debugzhao.immerse", category: "Sync")

    public init(containerID: String? = PersistenceController.configuredCloudKitContainer,
                notificationCenter: NotificationCenter = .default) {
        self.containerID = containerID
        self.notificationCenter = notificationCenter
        state = containerID == nil ? .off : .checking
    }

    public func start() {
        guard containerID != nil, observers.isEmpty else { return }
        observers.append(notificationCenter.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshAccount() }
        })
        observers.append(notificationCenter.addObserver(
            forName: NSPersistentCloudKitContainer.eventChangedNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let event = note.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
                as? NSPersistentCloudKitContainer.Event, let endDate = event.endDate else { return }
            let succeeded = event.succeeded
            let message = event.error.map(Self.describe)
            MainActor.assumeIsolated { self?.record(endDate: endDate, succeeded: succeeded, error: message) }
        })
        refreshAccount()
    }

    public func refreshAccount() {
        guard let containerID else { return }
        Task {
            do {
                let status = try await CKContainer(identifier: containerID).accountStatus()
                state = Self.state(for: status)
            } catch {
                logger.error("iCloud account status failed: \(error.localizedDescription, privacy: .public)")
                state = .temporarilyUnavailable
            }
        }
    }

    /// One line for the settings screen
    public var summary: String {
        switch state {
        case .off: "未开启，数据只保存在这台设备上"
        case .checking: "正在检查 iCloud…"
        case .noAccount: "未登录 iCloud，同步已暂停（数据仍保存在本机）"
        case .restricted: "iCloud 被限制使用（屏幕使用时间或描述文件），同步已暂停"
        case .temporarilyUnavailable: "iCloud 暂时不可用，稍后自动重试"
        case .available:
            if let lastError { "同步出错：\(lastError)" }
            else if let lastSync { "已开启 · 上次同步 \(lastSync.formatted(date: .omitted, time: .shortened))" }
            else { "已开启，等待首次同步" }
        }
    }

    func record(endDate: Date, succeeded: Bool, error: String?) {
        if succeeded {
            lastSync = endDate
            lastError = nil
        } else {
            lastError = error ?? "未知错误"
        }
    }

    static func state(for status: CKAccountStatus) -> State {
        switch status {
        case .available: .available
        case .noAccount: .noAccount
        case .restricted: .restricted
        case .temporarilyUnavailable, .couldNotDetermine: .temporarilyUnavailable
        @unknown default: .temporarilyUnavailable
        }
    }

    nonisolated static func describe(_ error: Error) -> String {
        switch (error as? CKError)?.code {
        case .quotaExceeded: "iCloud 空间不足"
        case .networkUnavailable, .networkFailure: "网络不可用"
        case .notAuthenticated: "未登录 iCloud"
        default: error.localizedDescription
        }
    }
}
