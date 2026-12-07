import Foundation
import Observation

/// iCloud key-value storage: `NSUbiquitousKeyValueStore` in the apps, a dictionary in tests
@MainActor
public protocol CloudKeyValueStore: AnyObject {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
    @discardableResult func synchronize() -> Bool
}

extension NSUbiquitousKeyValueStore: CloudKeyValueStore {}

/// User settings, stored in UserDefaults.
/// The ones in `syncedKeys` are also mirrored to iCloud so every device behaves the same; the rest describe
/// this device (Shortcuts names, permissions, onboarding) and stay local.
@MainActor
@Observable
public final class SettingsStore {
    public enum Key {
        public static let dndEnabled = "dnd.enabled"
        public static let dndOnShortcut = "dnd.onShortcut"
        public static let dndOffShortcut = "dnd.offShortcut"
        public static let dndActivatedByApp = "dnd.activatedByApp"
        public static let onboardingCompleted = "onboarding.completed"
        public static let progressMilestones = "notify.progressMilestones"
        public static let dailyReviewEnabled = "notify.dailyReview.enabled"
        public static let dailyReviewMinutes = "notify.dailyReview.minutes"
        public static let clockTimerEnabled = "clockTimer.enabled"
        public static let clockTimerShortcut = "clockTimer.shortcut"
        public static let autoFocusEnabled = "autoFocus.enabled"
        public static let dailyPlanEnabled = "dailyPlan.enabled"
        public static let dailyPlanLastShown = "dailyPlan.lastShown"
    }

    public static let defaultClockTimerShortcut = "Immerse 开始计时"
    /// Selectable percentages for progress reminders
    public static let milestoneOptions = [25, 50, 75, 80, 90]

    public static let defaultOnShortcut = "Immerse 开启勿扰"
    public static let defaultOffShortcut = "Immerse 关闭勿扰"

    /// Settings shared by all of the user's devices
    public nonisolated static let syncedKeys = [
        Key.progressMilestones, Key.dailyReviewEnabled, Key.dailyReviewMinutes, Key.autoFocusEnabled, Key.dailyPlanEnabled,
    ]

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var cloud: CloudKeyValueStore?
    /// Applying values that came from iCloud: don't echo them back up
    @ObservationIgnored private var isApplyingCloud = false
    @ObservationIgnored private var cloudObserver: NSObjectProtocol?

    /// Auto-enable Do Not Disturb during focus
    public var dndEnabled: Bool { didSet { defaults.set(dndEnabled, forKey: Key.dndEnabled) } }
    public var dndOnShortcut: String { didSet { defaults.set(dndOnShortcut, forKey: Key.dndOnShortcut) } }
    public var dndOffShortcut: String { didSet { defaults.set(dndOffShortcut, forKey: Key.dndOffShortcut) } }
    /// Do Not Disturb was turned on by Immerse: used to turn it off on relaunch after a crash
    public var dndActivatedByApp: Bool { didSet { defaults.set(dndActivatedByApp, forKey: Key.dndActivatedByApp) } }
    public var onboardingCompleted: Bool { didSet { defaults.set(onboardingCompleted, forKey: Key.onboardingCompleted) } }

    /// Send progress reminders when focus reaches these percentages (default 50%, 80%)
    public var progressMilestones: [Int] { didSet { defaults.set(progressMilestones, forKey: Key.progressMilestones); upload(progressMilestones, forKey: Key.progressMilestones) } }
    /// Daily reminder for tasks not yet completed
    public var dailyReviewEnabled: Bool { didSet { defaults.set(dailyReviewEnabled, forKey: Key.dailyReviewEnabled); upload(dailyReviewEnabled, forKey: Key.dailyReviewEnabled) } }
    /// Daily review reminder time: minutes since midnight (default 21:00)
    public var dailyReviewMinutes: Int { didSet { defaults.set(dailyReviewMinutes, forKey: Key.dailyReviewMinutes); upload(dailyReviewMinutes, forKey: Key.dailyReviewMinutes) } }
    /// Use a shortcut to start a countdown in Clock when focus begins
    public var clockTimerEnabled: Bool { didSet { defaults.set(clockTimerEnabled, forKey: Key.clockTimerEnabled) } }
    public var clockTimerShortcut: String { didSet { defaults.set(clockTimerShortcut, forKey: Key.clockTimerShortcut) } }
    /// Start focusing automatically when a timed event begins
    public var autoFocusEnabled: Bool { didSet { defaults.set(autoFocusEnabled, forKey: Key.autoFocusEnabled); upload(autoFocusEnabled, forKey: Key.autoFocusEnabled) } }
    /// Pop up "今日规划" the first time the app is opened each day
    public var dailyPlanEnabled: Bool { didSet { defaults.set(dailyPlanEnabled, forKey: Key.dailyPlanEnabled); upload(dailyPlanEnabled, forKey: Key.dailyPlanEnabled) } }
    /// When "今日规划" was last shown, so it only appears once a day
    public var dailyPlanLastShown: Date? { didSet { defaults.set(dailyPlanLastShown, forKey: Key.dailyPlanLastShown) } }

    // MARK: - iCloud

    /// Starts mirroring `syncedKeys` through iCloud. Values already in iCloud win (another device set them);
    /// keys iCloud doesn't have yet are filled from this device.
    public func attachCloud(_ cloud: CloudKeyValueStore, notificationCenter: NotificationCenter = .default) {
        self.cloud = cloud
        cloud.synchronize()
        applyCloudValues(for: Self.syncedKeys, uploadingMissing: true)
        cloudObserver = notificationCenter.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: nil, queue: .main
        ) { [weak self] note in
            let keys = note.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String] ?? Self.syncedKeys
            MainActor.assumeIsolated { self?.applyCloudValues(for: keys, uploadingMissing: false) }
        }
    }

    /// Copies iCloud's values for `keys` into this store (and, when asked, uploads the ones iCloud lacks)
    func applyCloudValues(for keys: [String], uploadingMissing: Bool) {
        guard let cloud else { return }
        isApplyingCloud = true
        defer { isApplyingCloud = false }
        for key in keys where Self.syncedKeys.contains(key) {
            let value = cloud.object(forKey: key)
            switch key {
            case Key.progressMilestones:
                if let value = value as? [Int] { progressMilestones = value } else if uploadingMissing { cloud.set(progressMilestones, forKey: key) }
            case Key.dailyReviewEnabled:
                if let value = value as? Bool { dailyReviewEnabled = value } else if uploadingMissing { cloud.set(dailyReviewEnabled, forKey: key) }
            case Key.dailyReviewMinutes:
                if let value = value as? Int { dailyReviewMinutes = value } else if uploadingMissing { cloud.set(dailyReviewMinutes, forKey: key) }
            case Key.autoFocusEnabled:
                if let value = value as? Bool { autoFocusEnabled = value } else if uploadingMissing { cloud.set(autoFocusEnabled, forKey: key) }
            case Key.dailyPlanEnabled:
                if let value = value as? Bool { dailyPlanEnabled = value } else if uploadingMissing { cloud.set(dailyPlanEnabled, forKey: key) }
            default:
                break
            }
        }
    }

    private func upload(_ value: Any, forKey key: String) {
        guard !isApplyingCloud, let cloud else { return }
        cloud.set(value, forKey: key)
        cloud.synchronize()
    }

    public func toggleMilestone(_ percent: Int) {
        if progressMilestones.contains(percent) {
            progressMilestones.removeAll { $0 == percent }
        } else {
            progressMilestones = (progressMilestones + [percent]).sorted()
        }
    }
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.dndEnabled: true,
            Key.dndOnShortcut: Self.defaultOnShortcut,
            Key.dndOffShortcut: Self.defaultOffShortcut,
            Key.progressMilestones: [50, 80],
            Key.dailyReviewEnabled: true,
            Key.dailyReviewMinutes: 21 * 60,
            Key.clockTimerEnabled: true,
            Key.clockTimerShortcut: Self.defaultClockTimerShortcut,
            Key.autoFocusEnabled: true,
            Key.dailyPlanEnabled: true,
        ])
        dndEnabled = defaults.bool(forKey: Key.dndEnabled)
        dndOnShortcut = defaults.string(forKey: Key.dndOnShortcut) ?? Self.defaultOnShortcut
        dndOffShortcut = defaults.string(forKey: Key.dndOffShortcut) ?? Self.defaultOffShortcut
        dndActivatedByApp = defaults.bool(forKey: Key.dndActivatedByApp)
        onboardingCompleted = defaults.bool(forKey: Key.onboardingCompleted)
        progressMilestones = (defaults.array(forKey: Key.progressMilestones) as? [Int]) ?? [50, 80]
        dailyReviewEnabled = defaults.bool(forKey: Key.dailyReviewEnabled)
        dailyReviewMinutes = defaults.integer(forKey: Key.dailyReviewMinutes)
        clockTimerEnabled = defaults.bool(forKey: Key.clockTimerEnabled)
        clockTimerShortcut = defaults.string(forKey: Key.clockTimerShortcut) ?? Self.defaultClockTimerShortcut
        autoFocusEnabled = defaults.bool(forKey: Key.autoFocusEnabled)
        dailyPlanEnabled = defaults.bool(forKey: Key.dailyPlanEnabled)
        dailyPlanLastShown = defaults.object(forKey: Key.dailyPlanLastShown) as? Date
    }
}
