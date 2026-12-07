import CloudKit
import Foundation
import Testing
@testable import ImmerseCore

@MainActor
struct CloudSyncStatusTests {
    @Test func 未配置容器时不碰CloudKit() {
        let status = CloudSyncStatus(containerID: nil, notificationCenter: NotificationCenter())
        status.start()
        #expect(status.state == .off)
        #expect(status.summary == "未开启，数据只保存在这台设备上")
    }

    @Test func 账号状态对应提示() {
        #expect(CloudSyncStatus.state(for: .noAccount) == .noAccount)
        #expect(CloudSyncStatus.state(for: .couldNotDetermine) == .temporarilyUnavailable)
        #expect(CloudSyncStatus.describe(CKError(.quotaExceeded)) == "iCloud 空间不足")
    }

    @Test func 同步成功清掉之前的错误() {
        let status = CloudSyncStatus(containerID: nil, notificationCenter: NotificationCenter())
        status.record(endDate: .now, succeeded: false, error: "网络不可用")
        #expect(status.lastError == "网络不可用")
        status.record(endDate: .now, succeeded: true, error: nil)
        #expect(status.lastError == nil)
        #expect(status.lastSync != nil)
    }
}
