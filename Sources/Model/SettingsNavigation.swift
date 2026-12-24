import Foundation

enum SettingsPage: String, CaseIterable {
    case agents = "Agents"
    case services = "Services"
    case limits = "Limits & Keys"
    case menuBar = "Menu Bar"
    case panel = "Panel"
    case icons = "Icons & Pets"
    case sounds = "Sounds & Alerts"
    case privacy = "Privacy"
    case about = "About & Updates"
}

/// Browsing and searching use the same sections. Search never reads an account value or a key.
enum SettingsTopic: CaseIterable {
    case claude, codex, cursor, antigravity, openCodeSessions, terminal, repair
    case services
    case accounts, claudeLimits, codexLimits, antigravityLimits, grok, opencode, resetOdds
    case appearance, activity, idle
    case blocks, layout, shortcut, motion, servers
    case menuIcon, claudePet, codexPet
    case attention, chime, paceAlerts, limitBack, notifications
    case analytics, access
    case version, updates, uninstall

    private var info: (page: SettingsPage, title: String, terms: String) {
        switch self {
        case .claude: return (.agents, "Claude Code", "connect sessions install hooks setup answer permission prompts in the panel allow deny агент сессии подключить хуки ответить разрешение")
        case .codex: return (.agents, "Codex", "connect sessions trust approve show file hooks.json подключить одобрить хуки")
        case .cursor: return (.agents, "Cursor", "connect editor and terminal sessions in local T3 Code hooks подключить редактор сессии")
        case .antigravity: return (.agents, "Antigravity", "agy terminal sessions in local T3 Code hooks подключить сессии")
        case .openCodeSessions: return (.agents, "OpenCode", "sessions in local T3 Code plugin подключить сессии")
        case .terminal: return (.agents, "Opening a session", "open the exact terminal tab focus iterm automation терминал вкладка фокус")
        case .repair: return (.agents, "Repair session hooks", "reinstall hooks and approve in Codex install again Claude node diagnostics хуки переустановить")
        case .services: return (.services, "Subscriptions and services", "show hide visible selection models подписки сервисы показать скрыть")
        case .accounts: return (.limits, "API keys", "set replace remove key refresh connected accounts subscription limits balance keychain ключ аккаунт лимиты")
        case .claudeLimits: return (.limits, "Claude limits", "check limits with Anthropic API OAuth account usage лимит подписка")
        case .codexLimits: return (.limits, "Codex limits", "check limits with Codex OpenAI account usage reserve лимит резерв")
        case .antigravityLimits: return (.limits, "Antigravity limits", "check limits with agy Google usage quota лимит квота")
        case .grok: return (.limits, "Grok limits", "check grok limits xAI usage pools лимит")
        case .opencode: return (.limits, "OpenCode Go limits", "check OpenCode Go limits usage quota лимит")
        case .resetOdds: return (.limits, "Limit reset odds", "fetch predictions from whenreset.app chance forecast ранний сброс лимитов прогноз")
        case .appearance: return (.menuBar, "Menu bar display", "appearance agent icons working session count icon only счётчик значок")
        case .activity: return (.menuBar, "Activity", "menu bar show elapsed time timer rotate thinking words duration switch to agent icons таймер время")
        case .idle: return (.menuBar, "When idle", "keep in menu bar always open quit оставлять значок выход простой")
        case .blocks: return (.panel, "Panel sections", "usage limits reset odds chance card sessions live MCP servers and tools show all sections панель сброс лимиты сессии")
        case .layout: return (.panel, "Limits layout", "show providers strip rows tabs switcher stack appearance вид лимиты строки")
        case .shortcut: return (.panel, "Keyboard shortcut", "open the panel from any app global hotkey hot key keys горячая клавиша сочетание клавиш открыть панель")
        case .motion: return (.panel, "Motion", "panel animations reduce movement level off subtle expressive анимация движение")
        case .servers: return (.panel, "Codex MCP servers", "include codex servers tools start сервер инструменты")
        case .menuIcon: return (.icons, "Claude menu bar icon", "color system orange crab walking claude spark code spinner pet значок цвет краб питомец")
        case .claudePet: return (.icons, "Claude session rows", "default pet companion icon animation питомец значок")
        case .codexPet: return (.icons, "Codex icon and session rows", "default pet companion animation питомец значок")
        case .attention: return (.sounds, "When a session needs you", "sound alert show a banner notification question approval permission off ответ вопрос звук баннер уведомление")
        case .chime: return (.sounds, "When a turn finishes", "sound chime completion every turn after minute minutes or more threshold off звук завершение")
        case .paceAlerts: return (.sounds, "Weekly limit warning", "warn when a week is spent too fast pace usage banner notification лимит неделя расход предупреждение уведомление")
        case .limitBack: return (.sounds, "Limit is back", "say when the 5-hour limit is back reset banner notification five лимит вернулся сброс пять часов уведомление")
        case .notifications: return (.sounds, "Notifications", "open notification settings system alerts macos permission banners уведомления")
        case .analytics: return (.privacy, "Anonymous usage ping", "send an anonymous daily report analytics telemetry opt out privacy статистика аналитика приватность")
        case .access: return (.privacy, "Data and permissions", "local network access privacy review terminal session hooks limit checks соединения данные разрешения")
        case .version: return (.about, "Version", "about release notes what's what’s new report a problem bug issue feedback github версия изменения сообщить о проблеме ошибка")
        case .updates: return (.about, "Updates", "check now download release what's what’s new обновления скачать")
        case .uninstall: return (.about, "Uninstall", "uninstall remove delete the app and its hooks move to trash удалить удаление приложение хуки корзина")
        }
    }

    var title: String { info.title }
    var page: SettingsPage { info.page }

    private func namesPage(_ query: String) -> Bool {
        page.rawValue.caseInsensitiveCompare(query.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
    }

    func services(matching query: String) -> [ModelService] {
        let services = self == .accounts ? ServiceUsageBoard.services : ModelService.allCases
        if namesPage(query) { return services }
        return services.filter { service in
            let name = self == .accounts ? service.accountTitle : service.selectionTitle
            return HistorySearch.matches(query, in: [title, info.terms, name, service.title])
        }
    }

    func matches(_ query: String) -> Bool {
        if self == .accounts || self == .services { return !services(matching: query).isEmpty }
        return namesPage(query) || HistorySearch.matches(query, in: [title, info.terms])
    }
}

struct SettingsNavigation {
    private(set) var page: SettingsPage = .agents
    var query = ""
    var searchText: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "….")))
    }
    var isSearching: Bool { !searchText.isEmpty }

    mutating func select(_ page: SettingsPage) {
        self.page = page
        query = ""
    }

    func topics(codexPresent: Bool, analyticsConfigured: Bool) -> [SettingsTopic] {
        let filter = searchText
        return SettingsTopic.allCases.filter { topic in
            if topic == .codexPet && !codexPresent { return false }
            if topic == .analytics && !analyticsConfigured { return false }
            return filter.isEmpty ? topic.page == page : topic.matches(filter)
        }
    }
}
