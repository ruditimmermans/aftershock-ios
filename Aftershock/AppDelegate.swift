//
//  AppDelegate.swift
//  Aftershock
//
//  Created by Anatoly Vdovichev on 24/03/2019.
//  Copyright © 2019 ASVCorp. All rights reserved.
//

import UIKit
import CoreData

@UIApplicationMain
class AppDelegate: UIResponder, UIApplicationDelegate {

    var window: UIWindow?
    private var lastLoadedRawSettings: SettingsHelper.RawSettings?


    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        // Override point for customization after application launch.
        let dictionary = Bundle.main.infoDictionary
        let version = (dictionary?["CFBundleShortVersionString"] as? String) ?? "2.3"
        Logger.instance.log(message: "AfterShock/iOS \(version)")

        retrieveSettings()
        PollScheduler.shared.registerBackgroundTask()
        setupRootNavigation()
        MailNotificationManager.shared.configure { [weak self] target in
            self?.openNotificationTarget(target)
        }
        return true
    }

    private func setupRootNavigation() {
        let mainVC = MainViewController()
        let navController = AfterShockNavigationController(rootViewController: mainVC)

        if window == nil {
            window = UIWindow(frame: UIScreen.main.bounds)
        }
        AfterShockTheme.applyAppearance(to: window)
        window?.rootViewController = navController
        window?.makeKeyAndVisible()
    }

    private func openNotificationTarget(_ target: MailNotificationTarget) {
        guard let navController = window?.rootViewController as? UINavigationController else {
            return
        }
        if navController.presentedViewController != nil {
            navController.dismiss(animated: false, completion: nil)
        }
        guard let rootVC = navController.viewControllers.first else {
            return
        }

        switch target {
        case .netmail(let messageId):
            let listVC = MessageListViewController(areaTag: MailStorage.netmailTag)
            var stack: [UIViewController] = [rootVC, listVC]
            if let messageId = messageId {
                let messages = MailStorage.shared.getMessages(inArea: MailStorage.netmailTag)
                if let index = messages.firstIndex(where: { $0.id == messageId }) {
                    stack.append(MessageDetailViewController(messages: messages, initialIndex: index))
                }
            }
            navController.setViewControllers(stack, animated: true)

        case .echomail(let areaTag, let messageId):
            let areasVC = AreasViewController()
            var stack: [UIViewController] = [rootVC, areasVC]
            if let areaTag = areaTag, !areaTag.isEmpty {
                let normalizedArea = areaTag.uppercased()
                let listVC = MessageListViewController(areaTag: normalizedArea)
                stack.append(listVC)
                if let messageId = messageId {
                    let messages = MailStorage.shared.getMessages(inArea: normalizedArea)
                    if let index = messages.firstIndex(where: { $0.id == messageId }) {
                        stack.append(MessageDetailViewController(messages: messages, initialIndex: index))
                    }
                }
            }
            navController.setViewControllers(stack, animated: true)
        }
    }

    func applicationWillResignActive(_ application: UIApplication) {
        // Sent when the application is about to move from active to inactive state. This can occur for certain types of temporary interruptions (such as an incoming phone call or SMS message) or when the user quits the application and it begins the transition to the background state.
        // Use this method to pause ongoing tasks, disable timers, and invalidate graphics rendering callbacks. Games should use this method to pause the game.
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        // Persist any queued read/metadata updates before suspension.
        MailStorage.shared.flushPendingWrites()
        // Schedule iOS Background App Refresh for the next configured FidoNet poll time.
        PollScheduler.shared.scheduleBackgroundRefreshIfNeeded()
    }

    func applicationWillEnterForeground(_ application: UIApplication) {
        // Called as part of the transition from the background to the active state; here you can undo many of the changes made on entering the background.
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        // Restart any tasks that were paused (or not yet started) while the application was inactive. If the application was previously in the background, optionally refresh the user interface.

        // Reload application settings only if they changed or have not been loaded yet //
        retrieveSettings()
        AfterShockTheme.applyAppearance(to: window)
        NodelistManager.shared.updateIfDue()
        MailNotificationManager.shared.refreshAuthorizationStatus { _ in
            MailNotificationManager.shared.updateApplicationBadge()
        }
    }

    func applicationWillTerminate(_ application: UIApplication) {
        // Called when the application is about to terminate. Save data if appropriate. See also applicationDidEnterBackground:.
        MailStorage.shared.flushPendingWrites()
        // Saves changes in the application's managed object context before the application terminates.
        self.saveContext()
    }

    // MARK: - Core Data stack

    lazy var persistentContainer: NSPersistentContainer = {
        /*
         The persistent container for the application. This implementation
         creates and returns a container, having loaded the store for the
         application to it. This property is optional since there are legitimate
         error conditions that could cause the creation of the store to fail.
        */
        let container = NSPersistentContainer(name: "Aftershock")
        container.loadPersistentStores(completionHandler: { (storeDescription, error) in
            if let error = error as NSError? {
                // Replace this implementation with code to handle the error appropriately.
                // fatalError() causes the application to generate a crash log and terminate. You should not use this function in a shipping application, although it may be useful during development.
                 
                /*
                 Typical reasons for an error here include:
                 * The parent directory does not exist, cannot be created, or disallows writing.
                 * The persistent store is not accessible, due to permissions or data protection when the device is locked.
                 * The device is out of space.
                 * The store could not be migrated to the current model version.
                 Check the error message to determine what the actual problem was.
                 */
                fatalError("Unresolved error \(error), \(error.userInfo)")
            }
        })
        return container
    }()

    // MARK: - Core Data Saving support

    func saveContext () {
        let context = persistentContainer.viewContext
        if context.hasChanges {
            do {
                try context.save()
            } catch {
                // Replace this implementation with code to handle the error appropriately.
                // fatalError() causes the application to generate a crash log and terminate. You should not use this function in a shipping application, although it may be useful during development.
                let nserror = error as NSError
                fatalError("Unresolved error \(nserror), \(nserror.userInfo)")
            }
        }
    }

    private func retrieveSettings() {
        let currentRaw = SettingsHelper.loadRawSettings()
        if let previous = lastLoadedRawSettings, previous == currentRaw, GlobalSettings.instance.settings != nil {
            return
        }
        lastLoadedRawSettings = currentRaw

        do {
            let validated = try SettingsHelper.validate(currentRaw)
            GlobalSettings.instance.settings = validated
            if let primary = validated.primaryAddress {
                Logger.instance.log(message: String(
                    format: NSLocalizedString("Ready: Node %@ -> Boss %@ (%@:%d)", comment: ""),
                    primary.string4D,
                    validated.uplinkFtnAddress.string4D,
                    validated.uplinkInetAddress,
                    validated.uplinkInetPort
                ))
            }
            PollScheduler.shared.refreshSchedule()
        } catch let settingsError as SettingsHelper.SettingsError {
            Logger.instance.log(message: SettingsHelper.getErrorMessage(error: settingsError))
            Logger.instance.log(message: NSLocalizedString(
                "Please tap the Settings icon to configure your FidoNet node and boss node",
                comment: ""))
            PollScheduler.shared.refreshSchedule()
        } catch {
            Logger.instance.log(message: error.localizedDescription)
        }
    }
}

