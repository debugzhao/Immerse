import Foundation
import Testing
@testable import ImmerseCore

@MainActor
struct SettingsStoreTests {
    private func freshDefaults() -> UserDefaults {
        let name = "immerse.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func 默认开启勿扰并使用默认快捷指令名称() {
        let settings = SettingsStore(defaults: freshDefaults())
        #expect(settings.dndEnabled)
        #expect(settings.dndOnShortcut == SettingsStore.defaultOnShortcut)
        #expect(settings.dndOffShortcut == SettingsStore.defaultOffShortcut)
        #expect(!settings.onboardingCompleted)
        #expect(!settings.dndActivatedByApp)
    }

    @Test func 修改后重新读取能保留() {
        let defaults = freshDefaults()
        let settings = SettingsStore(defaults: defaults)
        settings.dndEnabled = false
        settings.dndOnShortcut = "开勿扰"
        settings.dndActivatedByApp = true

        let reloaded = SettingsStore(defaults: defaults)
        #expect(!reloaded.dndEnabled)
        #expect(reloaded.dndOnShortcut == "开勿扰")
        #expect(reloaded.dndActivatedByApp)
    }
}

/// iCloud key-value storage in memory
@MainActor
final class FakeCloudStore: CloudKeyValueStore {
    var values: [String: Any] = [:]
    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
    func synchronize() -> Bool { true }
}

@MainActor
struct SettingsCloudSyncTests {
    private func freshDefaults() -> UserDefaults {
        let name = "immerse.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func 首次接入时云端已有的值优先缺的由本机补上() {
        let cloud = FakeCloudStore()
        cloud.values[SettingsStore.Key.dailyReviewMinutes] = 22 * 60
        let settings = SettingsStore(defaults: freshDefaults())
        settings.progressMilestones = [25, 75]

        settings.attachCloud(cloud, notificationCenter: NotificationCenter())

        #expect(settings.dailyReviewMinutes == 22 * 60)
        #expect(cloud.values[SettingsStore.Key.progressMilestones] as? [Int] == [25, 75])
        #expect(cloud.values[SettingsStore.Key.autoFocusEnabled] as? Bool == true)
    }

    @Test func 本机修改共享设置会上传设备设置不上传() {
        let cloud = FakeCloudStore()
        let settings = SettingsStore(defaults: freshDefaults())
        settings.attachCloud(cloud, notificationCenter: NotificationCenter())

        settings.dailyReviewEnabled = false
        settings.dndOnShortcut = "我的勿扰"

        #expect(cloud.values[SettingsStore.Key.dailyReviewEnabled] as? Bool == false)
        #expect(cloud.values[SettingsStore.Key.dndOnShortcut] == nil)
    }

    @Test func 其他设备改动后本机跟着更新() {
        let cloud = FakeCloudStore()
        let defaults = freshDefaults()
        let settings = SettingsStore(defaults: defaults)
        let center = NotificationCenter()
        settings.attachCloud(cloud, notificationCenter: center)

        cloud.values[SettingsStore.Key.progressMilestones] = [90]
        center.post(name: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: nil,
                    userInfo: [NSUbiquitousKeyValueStoreChangedKeysKey: [SettingsStore.Key.progressMilestones]])

        #expect(settings.progressMilestones == [90])
        // Persisted locally too, so it holds after a relaunch without network
        #expect(SettingsStore(defaults: defaults).progressMilestones == [90])
    }
}
