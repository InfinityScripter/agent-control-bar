import AppKit

extension StatusController {
    /// CONTROL_BAR_DIAGNOSE=idle-cpu, see main.swift. Prints its findings and exits with the
    /// verdict: 0 when the closed panel is gone and the idle cost is within IdleCPU.budgetPercent.
    func runIdleCPUCheck() {
        openPanel()
        let rows = sessions.count
        Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.closePanel()
            // Settle first: the launch and the open both start checks (MCP, limits) whose answers
            // are parsed here, and closing commits one last layout. That is work the app owes,
            // not idle cost.
            Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in
                guard let self else { return }
                // The exact half of the check. CPU time on a busy machine is noisy; a panel that
                // is still alive after closing is not, and a live hidden panel is what once burned
                // 40–80 % of a core for hours.
                let released = self.panelWindow == nil
                let cpu0 = IdleCPU.processSeconds(), wall0 = Date()
                Timer.scheduledTimer(withTimeInterval: 20, repeats: false) { _ in
                    let percent = IdleCPU.percent(cpuSeconds: IdleCPU.processSeconds() - cpu0,
                                                  wallSeconds: Date().timeIntervalSince(wall0))
                    let cheap = IdleCPU.withinBudget(percent)
                    print("closed panel released: " + (released ? "yes" : "NO  <-- it stays alive hidden"))
                    print(String(format: "idle cpu with the panel closed: %.1f%% of a core "
                                 + "(budget %.0f%%, %d sessions in the panel) %@",
                                 percent, IdleCPU.budgetPercent, rows, cheap ? "OK" : "OVER BUDGET"))
                    exit(released && cheap ? 0 : 1)
                }
            }
        }
    }
}
