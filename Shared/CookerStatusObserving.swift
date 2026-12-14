import Foundation

/// What `CookerModel` reports to when it has a new real reading (or forgets the
/// cooker). The real implementation lives in the app target and fans out to the
/// Home Screen widget, the Live Activity and the timer reminder. The default is
/// a no-op so tests and non-iOS builds never pull in WidgetKit, ActivityKit or
/// UserNotifications.
@MainActor
protocol CookerStatusObserving: AnyObject {
    func cookerDidRead(_ status: CookerStatus)
    func cookerForgotten()
}

extension CookerStatusObserving {
    func cookerDidRead(_ status: CookerStatus) {}
    func cookerForgotten() {}
}
