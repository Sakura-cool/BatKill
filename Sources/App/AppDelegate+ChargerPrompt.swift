//  AppDelegate+ChargerPrompt.swift
//  BatKill
//
//  System-notification side of the AC "charger cannot keep up" prompt
//  (v0.3.0 AC-1013): the notification category with its two actions and the
//  delegate that routes them. The corner prompt lives in
//  AppDelegate+ChargerGate.swift.

import Foundation
import UserNotifications

extension AppDelegate {
    /// Notification category carrying the prompt's two actions (AC-1013).
    static let chargerPromptCategory = "BATKILL_CHARGER_POWER"
    /// 「停止选中程序」action identifier.
    static let chargerPromptStopAction = "BATKILL_CHARGER_STOP"
    /// 「暂不处理」action identifier.
    static let chargerPromptDismissAction = "BATKILL_CHARGER_DISMISS"

    /// Registers the prompt category with its two actions once at launch.
    func registerChargerPromptCategory() {
        let stop = UNNotificationAction(
            identifier: Self.chargerPromptStopAction,
            title: loc("Stop selected apps", "停止选中程序"),
            options: [])
        let dismiss = UNNotificationAction(
            identifier: Self.chargerPromptDismissAction,
            title: loc("Not now", "暂不处理"),
            options: [])
        let category = UNNotificationCategory(
            identifier: Self.chargerPromptCategory,
            actions: [stop, dismiss],
            intentIdentifiers: [],
            options: [])
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    /// Posts the prompt as a system notification carrying the two actions.
    func postChargerPowerNotification(body: String) {
        let content = UNMutableNotificationContent()
        content.title = "BatKill"
        content.body = body
        content.sound = .default
        content.categoryIdentifier = Self.chargerPromptCategory
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// Routes the notification's action buttons to the same handlers the
    /// corner prompt uses.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        switch response.actionIdentifier {
        case Self.chargerPromptStopAction:
            handleChargerPromptStop()
        case Self.chargerPromptDismissAction:
            handleChargerPromptDismiss()
        default:
            break
        }
        completionHandler()
    }
}
