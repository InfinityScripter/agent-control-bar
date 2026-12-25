import Cocoa
import UserNotifications

// Banners for the MCP picture and the sessions waiting for you, and the one macOS permission this
// app asks for.

extension StatusController: UNUserNotificationCenterDelegate {
    /// Takes the clicks on banners, and drops the "needs you" ones an earlier run left behind:
    /// this run posts its own for every session that still waits.
    func startNotifications() {
        guard Bundle.main.bundleIdentifier != nil else { return }  // see notify(): traps bundle-less
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.getDeliveredNotifications { [weak self] delivered in
            let ids = delivered.map(\.request.identifier)
            DispatchQueue.main.async {
                guard let self else { return }
                // The first tick may have posted under the same id by now.
                center.removeDeliveredNotifications(withIdentifiers: ids.filter {
                    NeedsYouBanner.sessionKey(in: $0).map { !self.needsYouBanners.contains($0) } ?? false
                })
            }
        }
        refreshNotificationAuthStatus()
    }

    /// Our own window in front, Settings for one, does not swallow the banner.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler present: @escaping (UNNotificationPresentationOptions) -> Void) {
        present([.banner, .list, .sound])
    }

    /// A click on "needs you" opens that session; on any other banner, the panel it speaks about.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        let session = NeedsYouBanner.sessionKey(in: response.notification.request.identifier)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let session { self.openSession(session) { self.openPanel(showLive: true) } } else { self.openPanel() }
        }
        done()
    }

    /// Posts a banner for each session that has just started waiting, and takes it away once the
    /// session has its answer.
    func updateNeedsYouBanners(asking: [String]) {
        if needsYouBanner {
            for key in asking {
                guard let banner = sessions[key].flatMap(NeedsYouBanner.init) else { continue }
                needsYouBanners.insert(key)
                // Silent: the cue for the same moment is its own setting.
                notify(title: banner.title, body: banner.body, id: NeedsYouBanner.id(for: key), sound: nil) {
                    [weak self] in self?.needsYouBanners.contains(key) == true
                }
            }
        }
        let answered = needsYouBanners.filter { sessions[$0]?.eff != "permission" }
        guard !answered.isEmpty, Bundle.main.bundleIdentifier != nil else { return }
        needsYouBanners.subtract(answered)
        UNUserNotificationCenter.current()
            .removeDeliveredNotifications(withIdentifiers: answered.map(NeedsYouBanner.id(for:)))
    }

    /// A server falling over is worth interrupting for; a tool count moving is not — that is
    /// usually the user, one click ago, in this very menu.
    func notifyMCPChange() {
        // Keyed on the change's own timestamp: freshChange() keeps answering with the same
        // change for its whole 45 s window, and this runs from every runBackend completion AND
        // the mtime tick — without the key, a toggle seconds after "server went down" posted
        // the same banner a second time.
        guard let change = mcp.freshChange(), change.deservesNotification,
              change.at != lastNotifiedChangeAt else { return }
        lastNotifiedChangeAt = change.at
        for banner in change.notifications { notify(title: banner.title, body: banner.body) }
    }

    /// Once per launch, the first time a poll of this launch reports Claude Code signed out.
    /// Checked on every tick rather than only when the file changes: the API switch can be turned
    /// on after the file was written, and the other writer's figures can go stale after it — both
    /// still deserve the one banner. Only once because the file keeps saying the same thing every
    /// five minutes until the user signs in, and the panel carries the standing reminder.
    func notifyLimitsSignedOut() {
        guard !limitsNoticeSent,
              LimitsStatus.signedOutBannerDue(limitsStatus, oauthLimits: oauthLimits,
                                              figuresTs: limits?.ts, launchedAt: launchedAt,
                                              claudeShown: agentDisplay.inPanel(Provider.claude.id))
        else { return }
        limitsNoticeSent = true
        notify(title: "Claude Code is signed out",
               body: "Limits stopped updating. Open the panel to sign in.")
    }

    /// Up to three banners a week per agent: a third of the weekly limit gone, half of it, and
    /// a tenth left — each only while the limit is being spent faster than the week passes, and
    /// each once. The line on the limit bar says the same to someone looking at the panel; this
    /// is for someone who is not, while there is still time to slow down.
    ///
    /// Asked on every tick, like the signed-out banner: the figures arrive from two files on
    /// their own schedules, and the tracker answers with nothing unless a mark was just passed.
    func notifyPace(now: Double) {
        guard paceAlertsOn else { return }
        let due = paceAlertTracker.consume(limitsBoard.shown(at: now), now: now)
        guard !due.isEmpty else { return }
        // Saved before anything is posted, so a relaunch cannot say it again.
        UserDefaults.standard.set(paceAlertTracker.json, forKey: "paceAlertLedger")
        for alert in due {
            notify(title: alert.title(agent: Provider.named(alert.provider).title),
                   body: alert.body(resetsIn: UsageLimitText.duration(alert.resets - now)))
        }
    }

    /// Off forgets what was said, so switching it back on speaks about the week as it stands.
    func applyPaceAlerts(_ on: Bool) {
        paceAlertsOn = on
        UserDefaults.standard.set(on, forKey: "paceAlerts")
        if !on {
            paceAlertTracker = PaceAlertTracker()
            UserDefaults.standard.removeObject(forKey: "paceAlertLedger")
        }
    }

    /// One banner per five-hour window that ran low, at the time it resets. Asked on every tick,
    /// which is also what notices that the time has come.
    func notifyLimitBack(now: Double) {
        guard limitBackOn else { return }
        let before = limitBackTracker
        let due = limitBackTracker.consume(limitsBoard.shown(at: now), now: now)
        // Saved before anything is posted, so a relaunch cannot say it again.
        if limitBackTracker != before {
            UserDefaults.standard.set(limitBackTracker.json, forKey: "limitBackLedger")
        }
        for provider in due {
            notify(title: "\(Provider.named(provider).title): 5-hour limit is back",
                   body: "The window that was nearly used up has reset.")
        }
    }

    func applyLimitBack(_ on: Bool) {
        limitBackOn = on
        UserDefaults.standard.set(on, forKey: "limitBack")
        if !on {
            limitBackTracker = LimitBackTracker()
            UserDefaults.standard.removeObject(forKey: "limitBackLedger")
        }
    }

    /// Notifications were posted without permission ever being asked for — `requestAuthorization`
    /// appears nowhere in this project's history — so macOS declined every one of them: an app
    /// sitting at `.notDetermined` is not prompted on delivery, the request simply fails, and the
    /// only trace was an NSLog nobody reads. Asked here rather than
    /// at launch, so the prompt arrives attached to a real event — a server that just fell over —
    /// instead of ambushing the first launch.
    ///
    /// A refusal is remembered, not retried: macOS shows the system dialog once per app, ever —
    /// no later version, reinstall or second `requestAuthorization` brings it back, only the user
    /// in System Settings. So a denial used to be swallowed whole, and someone who declined a year
    /// ago could never learn why alerts stopped. Settings distinguishes a refusal from an app
    /// that has yet to ask, which has no entry in System Settings.
    ///
    /// `stillDue` is asked on the main thread right before posting: the first banner waits for the
    /// permission dialog, and its reason may be gone by the time that is answered.
    func notify(title: String, body: String, id: String = UUID().uuidString,
                sound: UNNotificationSound? = .default, stillDue: @escaping () -> Bool = { true }) {
        // UNUserNotificationCenter.current() traps (NSInternalInconsistencyException,
        // "bundleProxyForCurrentProcess is nil") when the process runs outside an .app bundle —
        // which is exactly how the diagnostic modes (CONTROL_BAR_DUMP_MENU/DIAGNOSE) and ad-hoc
        // builds run the bare binary. No bundle, no notification delivery anyway.
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = sound
        let center = UNUserNotificationCenter.current()
        let deliver = {
            DispatchQueue.main.async {
                guard stillDue() else { return }
                center.add(
                    UNNotificationRequest(identifier: id, content: content, trigger: nil)
                ) { error in if let error { NSLog("ClaudeControlBar: notification failed: \(error)") } }
            }
        }
        center.getNotificationSettings { [weak self] settings in
            if settings.authorizationStatus == .notDetermined {
                center.requestAuthorization(options: [.alert, .sound]) { granted, error in
                    if let error { NSLog("ClaudeControlBar: notification permission: \(error)") }
                    // The system now holds the stored answer; the one canonical mapping reads it
                    // back, rather than a second spelling (!granted) drifting beside it.
                    self?.refreshNotificationAuthStatus()
                    if granted { deliver() }
                }
                return
            }
            let status = settings.authorizationStatus
            DispatchQueue.main.async { self?.notificationAuthorization = status }
            if status != .denied { deliver() }
        }
    }

    /// The stored answer, refreshed at launch and whenever the Settings window becomes key:
    /// flipping the switch in System Settings must clear the row there without a restart.
    func refreshNotificationAuthStatus() {
        guard Bundle.main.bundleIdentifier != nil else { return }  // see notify(): traps bundle-less
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            DispatchQueue.main.async {
                self?.notificationAuthorization = settings.authorizationStatus
            }
        }
    }
}
