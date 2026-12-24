#!/usr/bin/env python3
"""Agent Control Bar — MCP-бэкенд: состояние серверов, инструменты, переключатели.

Работает только со стандартной библиотекой: скрипт вызывается из GUI-приложения,
где PATH урезан и никакого pyenv нет.

Разделение труда в приложении: сессии и их контекст ведут Node-хуки (state.d/),
MCP-картину ведёт этот скрипт (mcp.json), рисует всё Swift.

Команды:
    refresh          проверить всё заново и переписать mcp.json (медленно, ~7 сек)
    report           человекочитаемая карта
    toggle-server    выключить/включить сервер целиком
    toggle-tool      выключить/включить отдельный инструмент
    statusline       перехват лимитов: --install / --uninstall / --heal (перенацелить мёртвую обёртку) / без флага — статус
    limits           спросить лимиты аккаунта у эндпоинта и переписать limits.json и account.json
    claude-login     открыть Terminal с `claude auth login` — кнопка «Sign in» в панели
    claude-history   прочитать последние разговоры Claude Code и переписать history.json
    claude-reset-credit <id>  потратить накопленный сброс лимитов Claude; исход — в reset-credit-result.json
    codex-limits     получить текущую квоту Codex и codex/account.json; rollout — запасной источник
    antigravity-limits  спросить квоту Antigravity у agy (agy usage --json) и переписать antigravity/limits.json
    grok-limits      спросить лимит плана Grok у grok (grok usage --json) и переписать grok/limits.json
    opencode-limits  спросить лимиты подписки OpenCode Go у opencode.ai и переписать opencode/limits.json
    codex-reset-credit        потратить накопленный сброс лимитов Codex; исход — в codex/reset-credit-result.json
    usage            пересчитать историю расхода (стоимость и токены) в usage/summary.json; --refresh — по кнопке
    codex-attention  снять живое ожидание разрешения Codex и переписать codex/attention.json
    codex-history    прочитать последние сессии Codex и переписать codex/history.json
    codex-mcp        серверы MCP Codex: refresh | toggle-server | toggle-tool
    codex-hooks      спросить Codex, каким нашим хукам он не доверяет; approve — одобрить их
    doctor           проверить окружение и показать, что откуда берётся
"""

import calendar
import glob
import hashlib
import json
import math
import os
import re
import shlex
import sys
import time

# Запущенный как скрипт, этот модуль зовётся __main__, а mcpbar_codex импортирует его обратно
# как `mcpbar`. Без этого имени тот импорт исполнил бы весь файл второй раз, отдельным модулем
# со своими глобальными переменными.
if __name__ == "__main__":
    sys.modules.setdefault("mcpbar", sys.modules[__name__])

HOME = os.path.expanduser("~")
CLAUDE = os.path.join(HOME, ".claude")
ROOT = os.path.join(CLAUDE, "control-bar")
STATE = os.path.join(ROOT, "mcp.json")
LIMITS = os.path.join(ROOT, "limits.json")
LIMITS_STATUS = os.path.join(ROOT, "limits-status.json")
CLAUDE_LOGIN_COMMAND = os.path.join(ROOT, "claude-login.command")
# Сессии ведут Node-хуки: один файл на сессию, тот же каталог читает приложение.
# Свой реестр сессий скрипт не держит намеренно — два источника правды разошлись бы.
SESSIONS = os.path.join(ROOT, "state.d")
LOCK = os.path.join(ROOT, "refresh.lock")

CONFIG = os.path.join(HOME, ".claude.json")
SETTINGS = os.path.join(CLAUDE, "settings.json")
# Приставка наших бэкапов settings.json — всегда SETTINGS + ".bak-control-bar", и всегда
# собирается НА МЕСТЕ вызова, не константой: тесты подменяют SETTINGS на лету, а константа,
# вычисленная при импорте, один раз уже увела ротацию и свип в настоящий ~/.claude — с
# удалением настоящих бэкапов. Тем же литералом (другой язык) пользуется install.js.
NEEDS_AUTH = os.path.join(CLAUDE, "mcp-needs-auth-cache.json")
MCP_LOGS = os.path.join(HOME, "Library", "Caches", "claude-cli-nodejs", "*", "mcp-logs-*")
DESKTOP_SESSIONS = os.path.join(
    HOME, "Library", "Application Support", "Claude", "claude-code-sessions"
)
TRANSCRIPTS = os.path.join(CLAUDE, "projects", "*", "*.jsonl")
# Под этим именем сервисы лимитов (opencode.ai, Cursor) видят запросы с ключом или входом чужой
# программы: имя своё, а не той программы, — сервис вправе знать, кто его спрашивает.
LIMITS_USER_AGENT = "agent-control-bar (limits companion)"

TTL = int(os.environ.get("CONTROL_BAR_TTL", "600"))

OK, FAILED, PENDING, AUTH, OFF = "ok", "failed", "pending", "auth", "off"
UNKNOWN = "unknown"

# Насколько состояние плохо. Нужно там, где два одноимённых сервера сливаются в одну строку:
# остаётся худшее из состояний, иначе зелёный молча закрывает собой упавший сервер.
SEVERITY = {OK: 0, PENDING: 1, AUTH: 1, FAILED: 2}


# ──────────────────────────────────────────────────────────── язык

LANGS = ("en", "ru")


def detect_lang():
    """Язык интерфейса. Приложение и отчёт должны говорить одинаково."""
    forced = os.environ.get("CONTROL_BAR_LANG", "").lower()[:2]
    if forced in LANGS:
        return forced
    for var in ("LC_ALL", "LC_MESSAGES", "LANG"):
        if os.environ.get(var, "").lower().startswith("ru"):
            return "ru"
    # GUI-процессу переменных локали не достаётся — спрашиваем систему напрямую.
    try:
        import plistlib

        prefs = os.path.join(HOME, "Library", "Preferences", ".GlobalPreferences.plist")
        with open(prefs, "rb") as fh:
            languages = plistlib.load(fh).get("AppleLanguages") or []
        if languages and str(languages[0]).lower().startswith("ru"):
            return "ru"
    except Exception:
        pass
    return "en"


LANG = detect_lang()

STRINGS = {
    "group.user": ("LOCAL CONFIG  ~/.claude.json", "ЛОКАЛЬНЫЙ КОНФИГ  ~/.claude.json"),
    "group.claude.ai": ("CLAUDE.AI CONNECTORS", "КОННЕКТОРЫ CLAUDE.AI"),
    "group.plugin": ("FROM PLUGINS", "ОТ ПЛАГИНОВ"),
    "group.project": ("PROJECT  .mcp.json", "ПРОЕКТНЫЕ  .mcp.json"),
    "head.auth": ("WAITING FOR AUTHORISATION", "ЖДУТ АВТОРИЗАЦИИ"),
    "head.sessions": ("SESSIONS", "СЕССИИ"),
    "head.limits": ("LIMITS", "ЛИМИТЫ"),
    "auth.hint": ("/mcp to authorise", "/mcp → авторизовать"),
    "server.off": ("disabled", "выключен"),
    "server.restart": ("on, from the next session", "включён, со следующей сессии"),
    "server.project": ("project {dir}", "проект {dir}"),
    "open.settings": ("Open settings.json", "Открыть settings.json"),
    "server.muted": ("({n} disabled)", "({n} выключено)"),
    "tools.none": ("— tools", "— инстр."),
    "session.context": ("context {pct}%", "контекст {pct}%"),
    "session.spent": ("{used} of {total}", "{used} из {total}"),
    "limits.five": ("5 hours", "5 часов"),
    "limits.seven": ("7 days", "7 дней"),
    "limits.fable": ("Fable, 7 days", "Fable, 7 дней"),
    "limits.age": ("data {n} min old, source: {src}", "данным {n} мин, источник: {src}"),
    "limits.none": ("not measured yet", "ещё не измерены"),
    "error.check": ("Check failed: {e}", "Ошибка проверки: {e}"),
    "check.running": ("a check is already running — try again in a few seconds",
                      "проверка уже идёт — повтори через несколько секунд"),
    "summary": ("Total: {live}/{total} connected, {tools} {word}",
                "Итого: {live}/{total} на связи, {tools} {word}"),
    "summary.off": (", {n} disabled", ", {n} выключено"),
    "summary.auth": (", {n} unauthorised", ", {n} без авторизации"),
    "checked": ("Checked {n} s ago.", "Проверено {n} сек назад."),
    "err.nobinary": ("claude binary not found", "не нашла бинарь claude"),
    "err.timeout": ("claude mcp list timed out", "claude mcp list не ответил вовремя"),
    "err.empty": ("empty output", "пустой вывод"),
    "doc.binary": ("claude binary", "бинарь claude"),
    "doc.settings": ("settings", "настройки"),
    "doc.state": ("state", "состояние"),
    "doc.sessions": ("sessions registered", "сессий зарегистрировано"),
    "doc.off": ("servers disabled", "выключено серверов"),
    "doc.rules": ("tool rules", "правил на инструменты"),
    "doc.windows": ("model windows cached", "окон моделей в кеше"),
    "doc.missing": ("NOT FOUND", "НЕ НАЙДЕН"),
    "doc.nofile": ("no file", "нет файла"),
    "doc.nostate": ("not collected yet", "ещё не собрано"),
    "lang": ("interface language", "язык интерфейса"),
    "sl.nowrapper": ("statusline.sh not found next to the script",
                     "statusline.sh не найден рядом со скриптом"),
    "sl.already": ("already installed", "уже установлен"),
    "sl.busy": ("settings.json is being edited by someone else — nothing written",
                "settings.json прямо сейчас правит кто-то ещё — ничего не записано"),
    "sl.installed": ("installed; previous command saved: {cmd}",
                     "установлен; прежняя команда сохранена: {cmd}"),
    "sl.nocommand": ("(there was none)", "(её не было)"),
    "sl.notours": ("not installed — the statusLine is not ours, leaving it alone",
                   "не установлен — statusLine не наш, ничего не трогаю"),
    "sl.changed": ("not removed — the statusLine was changed after install, leaving it alone",
                   "не снят — statusLine изменён после установки, ничего не трогаю"),
    "sl.restored": ("restored: {cmd}", "возвращено: {cmd}"),
    "sl.removed": ("(statusLine removed)", "(statusLine удалён)"),
    "sl.on": ("capture on", "перехват включён"),
    "sl.off": ("capture off", "перехват выключен"),
    "sl.current": ("current command: {cmd}", "текущая команда: {cmd}"),
    "sl.unset": ("(statusLine not configured)", "(statusLine не настроен)"),
    "sl.healed": ("statusLine wrapper re-pointed to {path}",
                  "обёртка statusLine перенацелена на {path}"),
    "sl.healthy": ("statusLine wrapper is alive", "обёртка statusLine жива"),
    "lim.notoken": ("no token: Claude Code is not logged in via browser OAuth",
                    "нет токена: Claude Code не залогинен через браузерный OAuth"),
    "lim.failed": ("poll failed: {e}", "опрос не удался: {e}"),
    "lim.empty": ("the response carried no limit windows", "ответ без единого окна лимитов"),
    "lim.updated": ("updated: {w}", "обновлено: {w}"),
    "login.opened": ("opened Terminal with claude auth login",
                     "открыла Terminal с claude auth login"),
    "login.missing": ("claude not found — Terminal shows what to do",
                      "claude не найден — Terminal скажет, что делать"),
    "login.openfailed": ("Terminal did not open ({e}); run the file by hand: {path}",
                         "Terminal не открылся ({e}); запусти файл вручную: {path}"),
    "codex.absent": ("no ~/.codex — Codex CLI is not installed here",
                     "нет ~/.codex — Codex CLI на этой машине не стоит"),
    "codex.nosnapshot": ("no rollout carries a limits snapshot yet",
                         "ни в одном rollout ещё нет снимка лимитов"),
    "codex.empty": ("the snapshot carried no limit windows",
                    "снимок без единого окна лимитов"),
    "codex.updated": ("updated: {w}", "обновлено: {w}"),
    "codex.nobinary": ("codex not found on PATH", "не нашла codex в PATH"),
    "codex.timeout": ("codex did not answer in time", "codex не ответил вовремя"),
    "codex.badreply": ("codex replied in a shape this build does not know",
                       "codex ответил в форме, которую эта сборка не знает"),
    "codex.noservers": ("no MCP servers in the Codex config",
                        "в конфиге Codex нет MCP-серверов"),
    "codex.servers": ("updated: {n} Codex MCP server", "обновлено: серверов MCP Codex — {n}"),
    "codex.login": ("run {cmd}", "выполни {cmd}"),
    "codex.unknown": ("no Codex server named {name} — refresh first",
                      "сервера Codex с именем {name} нет — сначала refresh"),
    "codex.hooks": ("hooks Codex has not been told to trust: {n}",
                    "хуков без доверия Codex: {n}"),
    "doc.codex": ("codex rollout", "rollout codex"),
    "doc.codexmcp": ("codex mcp servers", "серверы mcp codex"),
    "doc.codexhooks": ("codex hooks untrusted", "хуки codex без доверия"),
}


def t(key, **kw):
    text = STRINGS[key][0 if LANG == "en" else 1]
    return text.format(**kw) if kw else text


def plural_tools(count):
    if LANG == "en":
        return "tool" if count == 1 else "tools"
    tail, hundred = count % 10, count % 100
    if 11 <= hundred <= 14 or tail == 0 or tail >= 5:
        return "инструментов"
    return "инструмент" if tail == 1 else "инструмента"


# ──────────────────────────────────────────────────────────── общее

SECURE_DIR, SECURE_FILE = 0o700, 0o600


def secure_root(path=None):
    """Каталог состояния закрыт для всех, кроме владельца — снаружи и внутри.

    Домашний каталог на macOS открыт группе staff, а в ней состоят все локальные
    пользователи машины. Внутри лежат рабочие каталоги сессий и пути к их транскриптам,
    проценты лимитов аккаунта и — при CONTROL_BAR_DEBUG=1 — обрывки набранного.
    Рождалось это всё с umask, то есть 0644.

    Проход делается на каждый refresh, а не только при создании: обновление версии само по
    себе прав не чинит, и без прохода исправленными оказались бы только новые установки.
    """
    root = path or ROOT
    try:
        os.makedirs(root, mode=SECURE_DIR, exist_ok=True)
        os.chmod(root, SECURE_DIR)
    except OSError:
        return
    for current, dirs, files in os.walk(root):
        for name in dirs + files:
            target = os.path.join(current, name)
            # Симлинк пропускаем: chmod пошёл бы по ссылке и переписал права чужому файлу.
            if os.path.islink(target):
                continue
            try:
                os.chmod(target, SECURE_DIR if os.path.isdir(target) else SECURE_FILE)
            except OSError:
                # Ошибка на одном файле — не повод бросить остальные: хуки пишут сюда
                # параллельно, и исчезнувший временный файл оставлял бы весь каталог
                # незакрытым до следующего прохода.
                continue
    # Бэкапы settings.json живут не под ROOT, а рядом с оригиналом — и первый из них,
    # рождённый install.js до фикса прав, лежал 0644 с полным снимком настроек навсегда:
    # ротация честно «чужого не трогает», а перечитать права было некому. Файл с нашим
    # именным префиксом — наш; владельческие биты оставляем как есть, группу и остальных
    # снимаем. Симлинк пропускаем по той же причине, что и выше. chmod — только когда
    # есть что снимать: безусловный дёргал ctime каждых десяти минут на давно чистых
    # файлах. Провал chmod на снимке с секретами — не гонка ротации, а событие: одна
    # строка в problems.log, не молчание.
    for backup in glob.glob(SETTINGS + ".bak-control-bar*"):
        if os.path.islink(backup):
            continue
        try:
            mode = os.stat(backup).st_mode
        except OSError:
            continue
        if not mode & 0o077:
            continue
        try:
            os.chmod(backup, mode & 0o700)
        except FileNotFoundError:
            continue
        except OSError as exc:
            try:
                with open(os.path.join(ROOT, "problems.log"), "a") as fh:
                    fh.write(f"could not restrict permissions on {backup}: {exc}\n")
            except OSError:
                pass


def read_json(path, default=None):
    """Чтение с проверкой формы: распарсенное не того типа, что default, — это default.

    Половину этих файлов пишут чужие программы, половину может править человек: массив
    наверху там, где ждали словарь, ронял AttributeError'ом весь refresh (кеш десктопа и
    ответ лимитов — дважды чинившийся точечно один и тот же класс). default=None оставляет
    разбор как есть — три вызова осознанно различают «файла нет» и «форма не та».
    """
    try:
        with open(path) as fh:
            parsed = json.load(fh)
    except Exception:
        return default
    if default is not None and not isinstance(parsed, type(default)):
        return default
    return parsed


def mtime(path):
    """Время правки, 0 для исчезнувшего файла.

    Ключ сортировки не имеет права бросать. Логи MCP и транскрипты переписывает Claude Code, и
    файл, пропавший между glob() и sorted(), ронял OSError'ом весь refresh — вместе с картой,
    которую он собирал.
    """
    try:
        return os.path.getmtime(path)
    except OSError:
        return 0


def write_json(path, data, indent=None, mode=None):
    # Симлинк разрешается до цели: settings.json часто указывает в ~/dotfiles, а os.replace
    # заменяет саму ссылку обычным файлом — оригинал в dotfiles остаётся старым, и человек
    # тихо теряет синхронизацию своих настроек.
    path = os.path.realpath(path)
    # mode= как у secure_root(): первым командой на свежей машине может оказаться `limits`
    # или `doctor`, и без него ~/.claude/control-bar рождался с umask-правами (0755) и лежал
    # открытым staff-группе до первого refresh. На уже существующие каталоги mode не влияет.
    os.makedirs(os.path.dirname(path), mode=SECURE_DIR, exist_ok=True)
    tmp = f"{path}.{os.getpid()}.tmp"
    # Права исходника переезжают на замену. Временный файл рождается с umask процесса,
    # и без этого settings.json с правами 0600 после первого переключателя становился
    # 0644 — а в нём бывают env-значения MCP-серверов.
    if mode is None:
        try:
            mode = os.stat(path).st_mode & 0o777
        except OSError:
            pass
    # Дескриптор с 0600, а не open() с umask: содержимое попадает на диск раньше chmod,
    # и в этот промежуток временный файл иначе лежал бы читаемым для всей машины.
    with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as fh:
        json.dump(data, fh, ensure_ascii=False, indent=indent)
        if indent:
            fh.write("\n")
    if mode is not None:
        os.chmod(tmp, mode)
    os.replace(tmp, path)


def read_settings_for_edit():
    """Настройки под изменение: `(данные, отпечаток)`, либо `(None, "")` — не трогать.

    read_json() глушит любую ошибку и возвращает default — то есть «файла нет». Для чтения
    это безобидно, для записи катастрофа: человек правит settings.json
    руками, между двумя нажатиями файл невалиден, и один клик по переключателю заменял все
    его настройки единственным правилом deny. Здесь отсутствие файла и битый разбор — разные
    ответы, и второй означает отказ от операции.

    Отпечаток берётся с байтов и проверяется перед самой заменой: блокировка держит только
    процессы панели, а Claude Code и редактор человека её не берут.
    """
    try:
        with open(SETTINGS, "rb") as fh:
            raw = fh.read()
    except FileNotFoundError:
        return {}, ""
    except OSError:
        return None, ""
    try:
        return json.loads(raw), hashlib.sha256(raw).hexdigest()
    except ValueError:
        return None, ""


def settings_fingerprint():
    try:
        with open(SETTINGS, "rb") as fh:
            return hashlib.sha256(fh.read()).hexdigest()
    except FileNotFoundError:
        return ""
    except OSError:
        return None


def write_settings(data, expect=None):
    """settings.json человек правит руками — значит и мы пишем его для человека.

    Компактной записью первый же переключатель схлопывал файл пользователя в одну строку:
    ни прочитать, ни сравнить в git. Отступ тот же, что ставит сам Claude Code и hooks/install.js.

    `expect` — отпечаток той версии файла, на основе которой посчитаны данные. Не совпал,
    значит между чтением и заменой файл изменил кто-то ещё (Claude Code, редактор), и его
    правку затирать нельзя: возвращаем False, вызывающий отказывается от операции.
    """
    if expect is not None and settings_fingerprint() != expect:
        return False
    write_json(SETTINGS, data, indent=2)
    return True


def find_claude():
    for path in (
        os.path.join(HOME, ".local", "bin", "claude"),
        "/usr/local/bin/claude",
        "/opt/homebrew/bin/claude",
    ):
        if os.access(path, os.X_OK):
            return path
    import shutil

    found = shutil.which("claude")
    if found:
        return found
    # Установка через npm под nvm или в свой глобальный префикс: в PATH приложения этих папок нет.
    nvm = sorted(
        glob.glob(os.path.join(glob.escape(HOME), ".nvm", "versions", "node", "*", "bin", "claude")),
        key=lambda path: [int(part) for part in re.findall(r"\d+", path.split(os.sep)[-3])],
        reverse=True,
    )
    for path in nvm + [os.path.join(HOME, ".npm-global", "bin", "claude")]:
        if os.access(path, os.X_OK):
            # Сборка из npm может начинаться с `#!/usr/bin/env node`: под nvm node лежит рядом,
            # а при своём префиксе — там, куда его кладут Homebrew и установщик nodejs.org.
            os.environ["PATH"] = os.pathsep.join((os.environ.get("PATH", os.defpath),
                                                  os.path.dirname(path),
                                                  "/opt/homebrew/bin", "/usr/local/bin"))
            return path
    return None


# ──────────────────────────────────────────────────────────── состояние серверов

def parse_list_line(line):
    """`name: target - ✔ Connected` → запись о сервере.

    Имя режем по первому «двоеточие-пробел», а не по первому двоеточию: плагинные серверы
    называются plugin:figma:figma, и наивный split превращал их всех в «plugin».
    Статус берём по ПОСЛЕДНЕМУ « - »: у claude-mem команда запуска длиной 1400 символов
    и полна дефисов, по первому вхождению разбор бы развалился.
    """
    if ": " not in line or " - " not in line:
        return None
    name, rest = line.split(": ", 1)
    target, _, status = rest.rpartition(" - ")
    name, status = name.strip(), status.strip()
    if not name or not status:
        return None
    if "Connected" in status:
        state = OK
    elif "Pending" in status:
        state = PENDING
    else:
        state = FAILED
    return {"name": name, "target": target.strip(), "status": status, "state": state}


def run_health_check(cwd="/"):
    """`claude mcp list` — единственный источник живого статуса. Флага --json у неё нет.

    По умолчанию cwd закреплён на корне: ответ этой команды зависит от каталога запуска
    (local- и project-scope серверы видны только из своего проекта), а этот вызов строит
    ОБЩУЮ часть карты — user, плагины, коннекторы. Без закрепления картина зависела бы от
    того, откуда случайно запущено приложение.

    Для серверов проекта эта же команда зовётся ещё раз, с каталогом проекта. Так и надо:
    сам Claude Code решает, какой сервер из `.mcp.json` он готов поднять, а какой ждёт
    одобрения — и печатает второй как `⏸ Pending approval`, не подключаясь к нему. Читать
    чужой `.mcp.json` и запускать команду оттуда самим нельзя: одобрения у нас нет, спросить
    его мы не можем, а конфигурация приезжает вместе с репозиторием.
    """
    import subprocess

    claude = find_claude()
    if not claude:
        return [], t("err.nobinary")
    try:
        proc = subprocess.run(
            [claude, "mcp", "list"], capture_output=True, text=True, timeout=120, cwd=cwd
        )
    except subprocess.TimeoutExpired:
        return [], t("err.timeout")
    except Exception as exc:
        return [], str(exc)[:200]

    servers = [s for s in map(parse_list_line, proc.stdout.splitlines()) if s]
    if not servers:
        return [], (proc.stderr or proc.stdout or t("err.empty")).strip()[:200]
    return servers, None


# ──────────────────────────────────────────────────────────── число и имена инструментов

def counts_from_logs():
    """stdio-серверы печатают число инструментов в stderr при старте.

    Claude Code складывает stderr в ~/Library/Caches/claude-cli-nodejs/<cwd>/mcp-logs-<server>/,
    и переписывает на каждый `claude mcp list` — то есть refresh освежает их сам.
    Папки заведены на каждый cwd, поэтому берём запись с самым свежим mtime.
    В имени папки подчёркивания заменены дефисами: mcp-logs-my-server = my_server.
    """
    best = {}
    for folder in glob.glob(MCP_LOGS):
        server = os.path.basename(folder)[len("mcp-logs-") :]
        logs = sorted(glob.glob(folder + "/*.jsonl"), key=mtime, reverse=True)
        for log in logs[:3]:
            count = None
            try:
                with open(log) as fh:
                    for line in fh:
                        found = re.search(r"(\d+)\s+tools available", line)
                        if found:
                            count = int(found.group(1))
            except OSError:
                continue
            if count is not None:
                stamp = mtime(log)
                if server not in best or stamp > best[server][1]:
                    best[server] = (count, stamp)
                break
    return {k: v[0] for k, v in best.items()}


DESCRIPTIONS = os.path.join(ROOT, "descriptions.json")
DESCRIPTIONS_TTL = 24 * 3600
# Через сколько повторить опрос сервера, который на прошлой попытке не ответил.
FAILED_PROBE_RETRY = 3600
DESCRIPTIONS_FORMAT = 2


def describe_tool(tool):
    """Имя, описание и параметры — всё, что нужно карточке при наведении.

    Параметры лежат в inputSchema (это JSON Schema): properties плюс список required.
    Порядок properties оставляем как отдал сервер: он осмысленный, у большинства серверов
    обязательное идёт первым, и сортировка по алфавиту эту подсказку теряет.
    """
    # Форма на каждом уровне, не только у prop: инструмент приходит из кеша чужого приложения
    # или от чужого сервера, и строка на месте словаря (tools: ["имя"], inputSchema: "…")
    # роняла AttributeError'ом весь refresh — молча, stderr его процесса смотрит в DEVNULL.
    if not isinstance(tool, dict):
        return {"name": "", "description": "", "params": []}
    schema = tool.get("inputSchema") or tool.get("input_schema")
    schema = schema if isinstance(schema, dict) else {}
    required = schema.get("required")
    required = set(required) if isinstance(required, list) else set()
    props = schema.get("properties")
    params = [
        {
            "name": name,
            "type": (prop.get("type") if isinstance(prop, dict) else "") or "",
            "required": name in required,
            "description": ((prop.get("description") if isinstance(prop, dict) else "") or "").strip(),
        }
        for name, prop in (props.items() if isinstance(props, dict) else [])
    ]
    return {
        "name": tool.get("name") or "",
        "description": (tool.get("description") or "").strip(),
        "params": params,
    }


def ask_server_for_tools(name, config, timeout=20, cwd=None):
    """Спросить у сервера его инструменты по протоколу MCP (JSON-RPC поверх stdio).

    Ни логи, ни транскрипты описаний не содержат — их знает только сам сервер.
    Порядок обязательный: initialize → notifications/initialized → tools/list.
    Читаем построчно в отдельном потоке: иначе на таймауте всё виснет.
    """
    import queue
    import subprocess
    import threading

    command = config.get("command")
    if not command or config.get("type", "stdio") != "stdio":
        return None

    try:
        proc = subprocess.Popen(
            [command] + list(config.get("args") or []),
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            text=True, bufsize=1, env={**os.environ, **(config.get("env") or {})},
            # Сервер проекта запускается из своего проекта: относительные пути в его
            # команде и конфиге считаются от каталога, в котором живёт .mcp.json.
            cwd=cwd,
        )
    except Exception:
        return None

    lines = queue.Queue()

    def pump():
        try:
            for line in proc.stdout:
                lines.put(line)
        except Exception:
            pass
        lines.put(None)

    threading.Thread(target=pump, daemon=True).start()

    def send(payload):
        proc.stdin.write(json.dumps(payload) + "\n")
        proc.stdin.flush()

    def await_id(wanted, deadline):
        while time.time() < deadline:
            try:
                line = lines.get(timeout=max(0.1, deadline - time.time()))
            except Exception:
                return None
            if line is None:
                return None
            if not line.lstrip().startswith("{"):
                continue  # транспорт иногда пишет в stdout не-JSON
            message = read_json_line(line)
            if message and message.get("id") == wanted:
                return message
        return None

    deadline = time.time() + timeout
    tools = []
    try:
        send({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
            "protocolVersion": "2024-11-05", "capabilities": {},
            "clientInfo": {"name": "claude-control-bar", "version": "1.0"}}})
        if not await_id(1, deadline):
            return None
        send({"jsonrpc": "2.0", "method": "notifications/initialized"})

        cursor, request_id = None, 2
        while True:
            params = {"cursor": cursor} if cursor else {}
            send({"jsonrpc": "2.0", "id": request_id, "method": "tools/list", "params": params})
            answer = await_id(request_id, deadline)
            result = (answer or {}).get("result")
            if not isinstance(result, dict) or not isinstance(result.get("tools"), list):
                return None
            tools += [describe_tool(t) for t in result["tools"]]
            cursor = result.get("nextCursor")
            request_id += 1
            if not cursor:
                break
            if time.time() > deadline:
                return None
    except Exception:
        return None
    finally:
        # terminate() без wait() оставлял жить сервер, игнорирующий SIGTERM, — и кеш для
        # неответившего не заполняется, так что каждый следующий refresh плодил ему брата.
        # Ступени: закрыть stdin (stdio-серверам это штатный сигнал уйти) → SIGTERM →
        # два тика подождать → SIGKILL. wait() после kill забирает зомби.
        try:
            proc.stdin.close()
        except Exception:
            pass
        try:
            proc.terminate()
            try:
                proc.wait(timeout=2)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=2)
        except Exception:
            pass

    return tools or None


def refresh_descriptions(force=False):
    """Описания меняются редко, а опрос поднимает все серверы — держим сутки в кеше."""
    import threading

    cached = read_json(DESCRIPTIONS, {})
    # Выключенный сервер не запускаем. Опрос — это Popen его собственной команды, то есть панель
    # своими руками поднимала процесс, который пользователь её же тумблером погасил (проверено:
    # выключенный сервер с командой `touch marker` этот marker создавал). Ответ при этом даже не
    # нужен: выключенный сервер в контекст не попадает, описывать в карточке нечего.
    off = set(denied_servers())
    servers = {
        name: config
        for name, config in (read_json(CONFIG, {}).get("mcpServers") or {}).items()
        if name not in off
    }
    fresh_until = time.time() - DESCRIPTIONS_TTL
    # Формат записи версионируем: в первой версии параметров инструментов не было,
    # и без этой проверки карточка при наведении оставалась бы пустой ещё сутки —
    # ровно до истечения TTL, уже собранного старым кодом.
    todo = [
        (name, config) for name, config in servers.items()
        if force
        # Запись не той формы (руками правленный descriptions.json) — то же, что её нет:
        # .get на строке ронял AttributeError'ом весь refresh.
        or not isinstance(cached.get(name), dict)
        or (cached[name].get("ts") or 0) < fresh_until
        or cached[name].get("v") != DESCRIPTIONS_FORMAT
    ]
    if not todo:
        return cached

    results = {}
    lock = threading.Lock()

    def work(name, config):
        tools = ask_server_for_tools(name, config)
        if tools:
            with lock:
                results[name] = {
                    "ts": int(time.time()), "v": DESCRIPTIONS_FORMAT, "tools": tools
                }
        elif config.get("command") and config.get("type", "stdio") == "stdio":
            # Опрошенный и не ответивший stdio-сервер — тоже результат. Без записи каждый
            # refresh (раз в ~10 минут) заново поднимал его процесс и высиживал 20-секундный
            # таймаут — вечно. Штамп сдвинут в прошлое, чтобы попытка вернулась через час,
            # а не через сутки: сервер могли просто починить. Пустой список инструментов
            # attach_tools() и так замещает кешем десктопа или именами из транскриптов.
            # Только stdio с командой: для remote/SSE ask_server_for_tools() выходит сразу,
            # и запись о «неответившем» глушила бы кеш коннекторов на ровном месте.
            with lock:
                results[name] = {
                    "ts": int(time.time()) - DESCRIPTIONS_TTL + FAILED_PROBE_RETRY,
                    "v": DESCRIPTIONS_FORMAT, "tools": [],
                }

    threads = [threading.Thread(target=work, args=pair, daemon=True) for pair in todo]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join(timeout=30)

    cached.update(results)
    write_json(DESCRIPTIONS, cached)
    return cached


def connectors_from_desktop():
    """Коннекторы claude.ai в stderr молчат — их схемы кеширует десктоп-приложение.

    Кроме инструментов отсюда берётся uuid: именно он, а не отображаемое имя, стоит внутри
    имён инструментов коннектора (mcp__b3c4de1c-…__create_event), и без него правило deny
    собиралось из «claude.ai Google Calendar» и не совпадало ни с чем.
    """
    files = sorted(
        glob.glob(DESKTOP_SESSIONS + "/**/*.json", recursive=True),
        key=mtime,
        reverse=True,
    )
    for path in files[:200]:
        # Кеш пишет чужое приложение: словари в списке — не гарантия, а сегодняшняя
        # случайность. Неожиданная форма — «коннекторов нет», не AttributeError на весь
        # refresh; верхний уровень сверяет сама read_json.
        remote = read_json(path, {}).get("remoteMcpServersConfig")
        if remote and isinstance(remote, list):
            return {
                s["name"]: {
                    "uuid": s.get("uuid") or "",
                    "tools": [describe_tool(t) for t in
                              (s["tools"] if isinstance(s.get("tools"), list) else [])],
                }
                for s in remote
                if isinstance(s, dict) and s.get("name")
            }
    return {}


def tool_names_from_transcripts():
    """Имена инструментов нужны для поштучных запретов — их даёт только транскрипт.

    Claude Code пишет записи deferred_tools_delta с полными именами вида mcp__wiki__GetPageById.
    Свежий по mtime файл может дельт не содержать (транскрипты субагентов), поэтому ищем перебором.
    """
    files = sorted(glob.glob(TRANSCRIPTS), key=mtime, reverse=True)
    for path in files[:60]:
        names = []
        try:
            with open(path) as fh:
                for line in fh:
                    if '"deferred_tools_delta"' not in line:
                        continue
                    record = read_json_line(line)
                    delta = record.get("attachment") if isinstance(record, dict) else None
                    if not isinstance(delta, dict):
                        continue
                    for key in ("addedNames", "readdedNames"):
                        added = delta.get(key)
                        names += added if isinstance(added, list) else []
                    removed = delta.get("removedNames")
                    for gone in removed if isinstance(removed, list) else []:
                        if gone in names:
                            names.remove(gone)
        except OSError:
            continue
        if not names:
            continue
        grouped = {}
        for full in names:
            if not isinstance(full, str):
                continue
            parts = full.split("__", 2)
            if full.startswith("mcp__") and len(parts) == 3:
                grouped.setdefault(parts[1], []).append(parts[2])
        if grouped:
            return {k: sorted(v) for k, v in grouped.items()}
    return {}


def read_json_line(line):
    try:
        return json.loads(line)
    except Exception:
        return None


def classify(name, local_servers):
    if name.startswith("claude.ai "):
        return "claude.ai"
    if name.startswith("plugin:"):
        return "plugin"
    return "user" if name in local_servers else "project"


def short_name(name):
    """Имя без служебных приставок: claude.ai Figma → Figma, plugin:figma:figma → figma."""
    if name.startswith("claude.ai "):
        return name[len("claude.ai ") :]
    if name.startswith("plugin:"):
        return name.rsplit(":", 1)[-1]
    return name


def sanitized_prefix(name):
    """Отображаемое имя, приведённое к тому виду, в котором оно может стоять внутри имени
    инструмента: приставка «claude.ai » снимается, всё, кроме букв, цифр, дефиса и
    подчёркивания, становится подчёркиванием."""
    bare = name[len("claude.ai ") :] if name.startswith("claude.ai ") else name
    return re.sub(r"[^A-Za-z0-9_-]", "_", bare)


def tool_prefix(name, index=None, uuid=""):
    """Как сервер зовётся ВНУТРИ имени инструмента: mcp__<приставка>__<инструмент>.

    Это не то же самое, что отображаемое имя, и правило deny строится именно отсюда. Настоящие
    имена инструментов не содержат ни пробелов, ни двоеточий: plugin:claude-mem:mcp-search живёт
    в контексте как plugin_claude-mem_mcp-search, а коннектор claude.ai — под своим uuid. Правило,
    собранное из отображаемого имени, не совпадало ни с одним инструментом: тумблер в панели
    гас, а инструмент продолжал грузиться в каждой новой сессии — и счётчик «N/M tools on»
    обещал экономию контекста, которой не было.

    Транскрипт знает настоящие приставки, поэтому кандидат, который в нём нашёлся, побеждает
    догадку; догадка нужна для сервера, которым ещё ни разу не пользовались.
    """
    candidates = [c for c in (uuid, sanitized_prefix(name), name) if c]
    for candidate in candidates:
        if index and candidate.lower() in index:
            return candidate
    return candidates[0]


def session_cwds():
    """Каталоги проектов живых сессий, по state.d (живость — pid, как и везде)."""
    cwds = []
    for path in glob.glob(os.path.join(SESSIONS, "*.json")):
        info = read_json(path, {})
        # pid ≤ 0 — сигнал группе процессов, а не процессу: os.kill(0, 0) успешен всегда,
        # и битая запись с pid 0 становилась бессмертной «живой» сессией.
        try:
            pid = int(info.get("pid"))
            if pid <= 0:
                continue
            os.kill(pid, 0)
        except (OSError, ValueError, TypeError):
            continue
        cwd = info.get("cwd")
        if cwd and os.path.isdir(cwd) and cwd not in cwds:
            cwds.append(cwd)
    return cwds


def project_cwds(cwds, global_config):
    """Каталоги живых сессий, у которых вообще есть свои MCP-серверы.

    Нужно только чтобы не гонять `claude mcp list` (полминуты) по проектам, где искать
    нечего. Сами конфигурации отсюда никуда не идут: что из них поднимать, решает Claude
    Code — он один знает, какой сервер из `.mcp.json` человек одобрил.

    Два места, где живут серверы проекта: `~/.claude.json` → `projects[<cwd>].mcpServers`
    (их добавляет сам человек) и `<cwd>/.mcp.json` (приезжает вместе с репозиторием).
    """
    projects = (global_config or {}).get("projects") or {}
    out = []
    for cwd in cwds:
        has = bool((projects.get(cwd) or {}).get("mcpServers"))
        config = os.path.join(cwd, ".mcp.json")
        if not has and os.path.exists(config):
            parsed = read_json(config)
            # Файл есть, но не разбирается — проект всё равно идёт на проверку. Сломанная
            # конфигурация MCP как раз то, про что инструмент здоровья обязан сказать, а
            # read_json глушит ошибку разбора, и проект исчезал из карты целиком — вместе
            # с уже поднятыми серверами. Что там внутри, разбирает Claude Code, не мы.
            has = not isinstance(parsed, dict) or bool(parsed.get("mcpServers"))
        if has and cwd not in out:
            out.append(cwd)
    return out


def attach_tools(servers):
    """Проставить каждому серверу инструменты: имена, описания и счётчик.

    Источники по убыванию полноты: опрос самого сервера (даёт описания),
    кеш десктоп-приложения для коннекторов (тоже с описаниями),
    транскрипты (только имена — на них и падаем, если сервер не ответил).
    """
    counts = {k.replace("_", "-"): v for k, v in counts_from_logs().items()}
    connectors = connectors_from_desktop()
    asked = refresh_descriptions()
    index = {k.lower(): v for k, v in tool_names_from_transcripts().items()}

    for entry in servers:
        bare = short_name(entry["name"])
        connector = connectors.get(bare) or {}
        # Форма кеша проверяется и здесь: descriptions.json лежит на диске и может быть
        # испорчен руками. Пустой ответ опроса (негативная запись) отдаёт слово кешу
        # десктопа, а не глушит его.
        probed = asked.get(entry["name"])
        described = probed.get("tools") if isinstance(probed, dict) else None
        described = [t for t in described or [] if isinstance(t, dict) and t.get("name")]
        if not described and connector:
            described = [t for t in connector.get("tools") or []
                         if isinstance(t, dict) and t.get("name")]
        prefix = tool_prefix(entry["name"], index, connector.get("uuid", ""))
        # Приставка едет в состояние: правило deny собирает приложение, и второй экземпляр этой
        # логики в Swift разошёлся бы с этим — ровно так и появилось правило, которое ничего
        # не запрещало.
        entry["toolPrefix"] = prefix
        names = sorted(t["name"] for t in described) if described else index.get(prefix.lower(), [])

        entry["toolNames"] = names
        entry["toolDocs"] = {t["name"]: t["description"] for t in described if t.get("description")}
        entry["toolParams"] = {t["name"]: t["params"] for t in described if t.get("params")}
        entry["tools"] = counts.get(bare.replace("_", "-"))
        # Счётчика из логов нет (коннекторы и плагины его не печатают) — считаем по именам.
        if entry["tools"] is None and names:
            entry["tools"] = len(names)


# ──────────────────────────────────────────────────────────── запреты

def denied_servers():
    """`deniedMcpServers` в settings.json — единственный способ выключить сервер глобально.

    Проверено запуском: запись объектная, плоскую строку Claude Code молча игнорирует.
    """
    raw = read_json(SETTINGS, {}).get("deniedMcpServers") or []
    return [d["serverName"] for d in raw if isinstance(d, dict) and "serverName" in d]


def denied_tools():
    """`permissions.deny` не просто запрещает вызов, а вырезает инструмент из контекста.

    Проверено: одно правило mcp__docs__read_page уменьшило список с 26 инструментов до 25.
    """
    # Форма, не только наличие: settings.json правят руками, и "permissions": [...] на месте
    # словаря ронял AttributeError'ом и refresh, и оба тумблера. Не та форма — правил нет.
    perms = read_json(SETTINGS, {}).get("permissions")
    deny = perms.get("deny") if isinstance(perms, dict) else None
    return [rule for rule in (deny if isinstance(deny, list) else [])
            if isinstance(rule, str) and rule.startswith("mcp__")]


def tool_denied(rules, prefix, tool):
    """Инструмент погашен правилом на весь сервер, точным именем или глобом.

    Первым аргументом идёт приставка из tool_prefix(), а не отображаемое имя: правило пишется
    ровно теми буквами, которыми Claude Code зовёт инструмент, иначе оно ничего не запрещает.
    """
    full = f"mcp__{prefix}__{tool}"
    for rule in rules:
        if rule == f"mcp__{prefix}" or rule == full:
            return True
        if rule.endswith("*") and full.startswith(rule[:-1]):
            return True
    return False


def backup_settings():
    # default=None намеренно, НЕ {}: бэкап обязан быть дословным снимком, а «файл не читается»
    # — поводом не бэкапить вовсе. read_json(SETTINGS, {}) записал бы пустышку поверх правды.
    settings = read_json(SETTINGS)
    if settings is None:
        return None
    # Имя несёт имя приложения и микросекунды. Приставка — граница ротации: голая маска
    # `.bak-2*` совпадала с любым датированным бэкапом рядом с настройками, в том числе
    # сделанным руками или другим инструментом, и чистка «наших десяти» удаляла чужое.
    # Микросекунды — потому что секундного разрешения мало: два быстрых переключения
    # попадали в один файл, и второй снимок молча не делался.
    from datetime import datetime

    stamp = datetime.now().strftime("%Y%m%d-%H%M%S-%f")
    path = f"{SETTINGS}.bak-control-bar-{stamp}"
    # Копии ещё нет, наследовать режим неоткуда — и при обычном umask 022 она рождалась 0644,
    # хотя сам settings.json стоит 0600 и хранит env MCP-серверов с токенами. Берём режим
    # исходника и в любом случае не шире владельца: резервная копия секрета — тот же секрет.
    try:
        mode = (os.stat(os.path.realpath(SETTINGS)).st_mode & 0o777) & 0o700
    except OSError:
        mode = 0o600
    write_json(path, settings, mode=mode)
    # Переключатель дёргают часто — храним десяток последних СВОИХ снимков, остальное чистим.
    # Ротация ходит строго по своей приставке: старые `.bak-<дата>` без неё, разовый
    # `.bak-control-bar` установщика хуков и любые чужие файлы не трогаются — доказать их
    # принадлежность приложению уже нельзя.
    ours = sorted(glob.glob(f"{SETTINGS}.bak-control-bar-2*"), reverse=True)
    for stale in ours[10:]:
        try:
            os.remove(stale)
        except OSError:
            pass
    return path


def patch_state_after_toggle():
    """Пересчитать в состоянии только то, что зависит от настроек.

    Полная проверка занимает семь секунд — для переключателя в меню это вечность.
    Здесь же переключатель обязан отзываться мгновенно, поэтому трогаем ровно
    признаки «выключен» и «погашенные инструменты», остальное оставляем как было.
    """
    data = load_state()
    if not data:
        return None
    off = set(denied_servers())
    rules = denied_tools()
    known = {s["name"] for s in data.get("servers", [])}
    local = set(read_json(CONFIG, {}).get("mcpServers") or {})

    for name in off - known:
        data.setdefault("servers", []).append({
            "name": name, "target": "", "status": t("server.off"), "state": OFF,
            "source": classify(name, local), "tools": None, "toolNames": [], "toolDocs": {},
            "toolPrefix": tool_prefix(name),
        })
    for entry in data.get("servers", []):
        entry["disabled"] = entry["name"] in off
        if entry["disabled"]:
            entry["state"] = OFF
        elif entry.get("state") == OFF:
            # Включили обратно: до следующей проверки честнее сказать «неизвестно», а не
            # рисовать зелёный кружок. Проверка приезжает следом — приложение заказывает её
            # сразу после переключения, а не ждёт своего десятиминутного таймера.
            entry["state"] = PENDING
            entry["status"] = t("server.restart")
        entry["deniedTools"] = [
            tool for tool in entry.get("toolNames", [])
            if tool_denied(rules, entry.get("toolPrefix") or entry["name"], tool)
        ]
    data["denyRules"] = rules
    write_json(STATE, data)
    return data


def settings_lock():
    """Эксклюзивная межпроцессная блокировка на всё время «прочитал → изменил → записал».

    Каждый клик по переключателю приложение запускает отдельным процессом на глобальной
    очереди, так что два быстрых клика реально работают параллельно. Атомарной записи мало:
    оба процесса читают одну версию файла, и чья запись вторая — тот и затёр чужое изменение
    (замер до блокировки: 43 потери на 50 прогонов двух одновременных переключений).
    Блокировка снимается сама при выходе процесса, зависший держатель не вечен.
    """
    import fcntl
    from contextlib import contextmanager

    @contextmanager
    def held():
        os.makedirs(ROOT, mode=SECURE_DIR, exist_ok=True)
        lock = os.path.join(ROOT, "settings.lock")
        with os.fdopen(os.open(lock, os.O_WRONLY | os.O_CREAT, SECURE_FILE), "w") as fh:
            fcntl.flock(fh, fcntl.LOCK_EX)
            try:
                yield
            finally:
                fcntl.flock(fh, fcntl.LOCK_UN)

    return held()


class Refused(Exception):
    """Переключатель, который скрипт делать не станет, и почему.

    Раньше все четыре исхода — нечитаемый settings.json, чужая форма ключа, «уже так» и
    гонка с чужой записью — печатались одним словом unchanged. «Я не тронул твой битый
    файл» и «уже выключено» — разные ответы, и человек в /mcp-health должен их различать.
    """


def toggle_server(name, turn_off):
    with settings_lock():
        return _toggle_server_locked(name, turn_off)


def _toggle_server_locked(name, turn_off):
    settings, seen = read_settings_for_edit()
    if settings is None:
        raise Refused("settings.json is unreadable or not valid JSON; nothing written")
    current = settings.get("deniedMcpServers")
    if current is None:
        current = []
    elif not isinstance(current, list):
        # Ключ есть, но не список — файл правили руками. Отказ, как на нечитаемом файле:
        # чинить чужую форму своим переключателем значит молча снести то, что там лежало.
        raise Refused("deniedMcpServers in settings.json is not a list; nothing written")
    kept = [
        d for d in current
        if not (isinstance(d, dict) and d.get("serverName") == name)
    ]
    if turn_off:
        kept.append({"serverName": name})
    if kept == current:
        return False
    backup_settings()
    if kept:
        settings["deniedMcpServers"] = kept
    else:
        settings.pop("deniedMcpServers", None)
    if not write_settings(settings, expect=seen):
        raise Refused("settings.json changed underneath the switch; nothing written")
    return True


def rule_for_tool(server, tool):
    """Правило deny для инструмента — и написания, которыми оно когда-то собиралось ошибочно.

    Приставку берём из состояния: её посчитал refresh, когда видел и транскрипты, и кеш
    десктопа. Ошибочные написания уходят вместе с рабочим правилом, иначе строка, которая
    ничего не запрещает, осталась бы в настройках пользователя навсегда.
    """
    known = {s["name"]: s.get("toolPrefix") for s in load_state().get("servers", [])}
    prefix = known.get(server) or tool_prefix(server)
    rule = f"mcp__{prefix}__{tool}"
    wrong = {f"mcp__{p}__{tool}" for p in (server, short_name(server), sanitized_prefix(server))}
    return rule, sorted(wrong - {rule})


def toggle_tool(rule, turn_off, stale=()):
    with settings_lock():
        return _toggle_tool_locked(rule, turn_off, stale)


def _toggle_tool_locked(rule, turn_off, stale=()):
    settings, seen = read_settings_for_edit()
    if settings is None:
        raise Refused("settings.json is unreadable or not valid JSON; nothing written")
    perms = settings.setdefault("permissions", {})
    if not isinstance(perms, dict):
        # setdefault вернул существующее значение не той формы (руками вписанный список).
        # Отказ, как на нечитаемом файле: crash внутри замка хуже честного «не вышло».
        raise Refused("permissions in settings.json is not an object; nothing written")
    deny = perms.get("deny")
    if deny is not None and not isinstance(deny, list):
        raise Refused("permissions.deny in settings.json is not a list; nothing written")
    current = list(deny or [])
    drop = {rule, *stale}
    kept = [r for r in current if r not in drop]
    if turn_off:
        kept.append(rule)
    if kept == current:
        return False
    backup_settings()
    if kept:
        perms["deny"] = kept
    else:
        # Не оставлять за собой пустой ключ: настройки должны вернуться ровно к тому,
        # что было до первого переключения.
        perms.pop("deny", None)
        if not perms:
            settings.pop("permissions", None)
    if not write_settings(settings, expect=seen):
        raise Refused("settings.json changed underneath the switch; nothing written")
    return True


# ──────────────────────────────────────────────────────── перехват statusLine

STATUSLINE_INNER = os.path.join(ROOT, "statusline-inner-command")
# Весь исходный объект statusLine, не только command: у него есть поддерживаемые поля
# (padding, refreshInterval, hideVimModeIndicator), и «сохранить только команду» значило
# молча снести их при установке и не вернуть при откате.
STATUSLINE_SAVED = os.path.join(ROOT, "statusline-saved.json")
# Точная команда, которую записала установка. Единственный надёжный ответ на вопрос «наш ли
# текущий statusLine»: сам факт существования сайдкаров таким ответом не является — они
# говорят лишь, что установка КОГДА-ТО была, а команду человек мог с тех пор сменить руками.
STATUSLINE_INSTALLED = os.path.join(ROOT, "statusline-installed.json")


def statusline_sidecars():
    """Один список на все операции: «след установки» обязан значить одно и то же в проверке,
    откате неудачной установки и чистке после отката — разные списки в этих местах уже успели
    разойтись на одну правку. Функция, а не кортеж-константа: тесты подменяют пути поимённо,
    и снимок, сделанный на импорте, смотрел бы мимо подмены — в настоящий домашний каталог."""
    return (STATUSLINE_SAVED, STATUSLINE_INNER, STATUSLINE_INSTALLED)


def drop_statusline_sidecars():
    for leftover in statusline_sidecars():
        try:
            os.remove(leftover)
        except OSError:
            pass


def find_statusline_wrapper():
    """Обёртка лежит рядом с этим скриптом, но раскладка разная в двух каналах поставки.

    В плагине и в репозитории это hooks/statusline.sh; внутри собранного .app всё
    вспомогательное сложено плоско в Contents/Resources.
    """
    here = os.path.dirname(os.path.abspath(__file__))
    parent = os.path.dirname(here)
    for candidate in (
        os.path.join(parent, "hooks", "statusline.sh"),
        os.path.join(parent, "statusline.sh"),
    ):
        if os.path.exists(candidate):
            return candidate
    return None


def statusline_script_words(command):
    """Слова команды с базовым именем statusline.sh — как их видит shell, не как подстроки.

    ~ и $HOME раскрыты, как раскрыл бы их shell: shlex этого не делает, и os.path.exists на
    сыром слове всегда отвечал «файла нет» — живая СВОЯ строка пользователя вида
    `bash "$HOME/.claude/statusline.sh"` (имя из документации Claude Code) при следе старой
    версии читалась как наша мёртвая обёртка, и починка переписывала её на нашу.
    """
    import shlex

    try:
        words = shlex.split(command)
    except ValueError:
        words = command.split()
    return [os.path.expandvars(os.path.expanduser(w)) for w in words
            if os.path.basename(w) == "statusline.sh"]


def statusline_ours(command):
    """Наша ли это команда statusLine.

    Не по подстроке «statusline.sh»: это имя из официального примера в документации Claude
    Code, так что своя строка состояния пользователя опознавалась как наша — install молча
    отвечал «уже установлен» и не делал ничего, а uninstall удалял чужую команду, которую
    никогда не сохранял. Признаки конкретные, по убыванию силы: команда буква в букву та,
    что записала установка; команда указывает на файл, лежащий рядом с ЭТИМ скриптом.

    След установки (сайдкары) сам по себе ответом НЕ является: человек мог сменить команду
    руками уже после установки, и «сайдкары есть, значит наша» затирало при откате его самую
    свежую настройку самой старой. Сайдкары участвуют только в узком унаследованном случае —
    запись установки ещё не велась, а команда указывает на statusline.sh, которого больше нет
    на диске: путь плагина несёт в себе номер версии и переезжает при каждом обновлении.
    Живая чужая строка состояния так выглядеть не может — её файл существует.
    """
    command = (command or "").strip()
    if not command:
        return False
    installed = read_json(STATUSLINE_INSTALLED, {}).get("command") or ""
    if command == installed.strip():
        return True
    named = statusline_script_words(command)
    wrapper = find_statusline_wrapper()
    if wrapper:
        mine = os.path.realpath(wrapper)
        if any(os.path.realpath(w) == mine for w in named):
            return True
    # Ниже — миграционный шим для установок, сделанных ДО появления файла-записи, и только
    # для них: запись есть и не совпала — команда чужая, «похоже на нашу» больше не аргумент.
    # Шим самозакрывается первой же установкой этой версии.
    if installed:
        return False
    if any(map(os.path.exists, statusline_sidecars())):
        return any(not os.path.exists(w) for w in named)
    return False


def statusline_command(settings):
    """Команда statusLine с проверкой формы: строка на месте объекта — «команды нет»,
    а не AttributeError (settings.json правят руками)."""
    entry = settings.get("statusLine")
    return ((entry.get("command") if isinstance(entry, dict) else "") or "").strip()


def statusline_state():
    current = statusline_command(read_json(SETTINGS, {}))
    return current, statusline_ours(current)


def statusline_install():
    """Обернуть уже настроенный statusLine, не потеряв его.

    Лимиты Claude Code не хранит на диске вовсе — они живут в памяти процесса и выходят
    наружу единственной дверью, payload'ом statusLine. Поэтому единственный бесплатный
    способ их увидеть — встать в эту дверь, ничего в ней не сломав.

    Пишется тем же контрактом, что и тумблеры: блокировка на всё время правки,
    read_settings_for_edit() вместо обычного read_json() и отпечаток при записи. Без него
    невалидный в этот момент settings.json (человек правит руками) читался как пустой, и файл
    целиком — вместе с permissions.deny и env, где лежат токены — заменялся одним ключом
    statusLine; резервной копии не оставалось тоже, backup_settings() на нечитаемом файле
    молча возвращает None.
    """
    wrapper = find_statusline_wrapper()
    if not wrapper:
        return t("sl.nowrapper")
    with settings_lock():
        settings, seen = read_settings_for_edit()
        if settings is None:
            return t("sl.busy")
        current = statusline_command(settings)
        if statusline_ours(current):
            return t("sl.already")

        backup_settings()
        os.makedirs(ROOT, mode=SECURE_DIR, exist_ok=True)
        original = settings.get("statusLine")
        # Целиком, включая None для «его не было»: по этой записи делается откат.
        write_json(STATUSLINE_SAVED, original)
        # Команду — отдельным файлом: её на каждой перерисовке читает bash-обёртка,
        # и парсить JSON ей нечем. Права 0600, как у всего в этом каталоге: с umask копия
        # чужой команды рождалась читаемой всей машине.
        tmp = STATUSLINE_INNER + ".tmp"
        with os.fdopen(
            os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, SECURE_FILE), "w"
        ) as fh:
            fh.write(current + "\n")
        os.replace(tmp, STATUSLINE_INNER)
        # Подменяется ровно одно поле. padding, refreshInterval, hideVimModeIndicator и что
        # там ещё настроено — остаются и продолжают действовать с обёрткой.
        installed = dict(original) if isinstance(original, dict) else {}
        installed.update({"type": "command", "command": f'bash "{wrapper}"'})
        write_json(STATUSLINE_INSTALLED, {"command": installed["command"]})
        settings["statusLine"] = installed
        if not write_settings(settings, expect=seen):
            # Сайдкары написаны до настроек, и раз настройки не изменились — следа установки
            # быть не должно: по нему следующая проверка отвечала бы «перехват стоит».
            drop_statusline_sidecars()
            return t("sl.busy")
        return t("sl.installed", cmd=current or t("sl.nocommand"))


def statusline_uninstall():
    with settings_lock():
        settings, seen = read_settings_for_edit()
        if settings is None:
            return t("sl.busy")
        current = statusline_command(settings)
        if not statusline_ours(current):
            # След установки есть, а команда уже другая: человек сменил statusLine руками
            # ПОСЛЕ установки. Восстановить «как было» = затереть его самую свежую настройку
            # самой старой, поэтому здесь остановка, а не откат.
            trace = any(map(os.path.exists, statusline_sidecars()))
            return t("sl.changed") if trace else t("sl.notours")
        saved = ""
        try:
            with open(STATUSLINE_INNER) as fh:
                saved = fh.read().strip()
        except OSError:
            pass
        backup_settings()
        if os.path.exists(STATUSLINE_SAVED):
            # Полный объект как он был. None означает «statusLine не был настроен вовсе».
            original = read_json(STATUSLINE_SAVED)
            if isinstance(original, dict):
                settings["statusLine"] = original
            else:
                settings.pop("statusLine", None)
        elif saved:
            # Установка старой версией: полного объекта нет, есть только команда.
            settings["statusLine"] = {"type": "command", "command": saved}
        else:
            settings.pop("statusLine", None)
        if not write_settings(settings, expect=seen):
            return t("sl.busy")
        drop_statusline_sidecars()
        return t("sl.restored", cmd=saved or t("sl.removed"))


def statusline_heal():
    """Перенацелить нашу мёртвую обёртку на живую, не трогая ничего чужого.

    Путь плагина несёт в себе номер версии, а имя .app сменилось при переименовании: после
    обновления команда в settings.json указывает на файл, которого больше нет, и Claude Code
    молча перестаёт звать строку состояния — лимиты в терминале застывают. Зовётся при каждом
    запуске приложения, поэтому в отличие от установки не трогает ни statusline-saved.json,
    ни внутреннюю команду человека: это починка пути, а не новая установка.
    """
    wrapper = find_statusline_wrapper()
    if not wrapper:
        return t("sl.nowrapper")
    with settings_lock():
        settings, seen = read_settings_for_edit()
        if settings is None:
            return t("sl.busy")
        current = statusline_command(settings)
        if not statusline_ours(current):
            return t("sl.off")
        if any(map(os.path.exists, statusline_script_words(current))):
            return t("sl.healthy")
        backup_settings()
        healed = dict(settings["statusLine"])
        healed["command"] = f'bash "{wrapper}"'
        settings["statusLine"] = healed
        if not write_settings(settings, expect=seen):
            return t("sl.busy")
        # Запись установки — после настроек, не до: оборвись процесс между ними, старая запись
        # с новой командой всё равно опознаётся как наша (файл лежит рядом со скриптом), а новая
        # запись со старой командой сделала бы её чужой — и починка больше не повторилась бы.
        write_json(STATUSLINE_INSTALLED, {"command": healed["command"]})
        return t("sl.healed", path=wrapper)


# ──────────────────────────────────────────────────────────── вход в Claude Code

def claude_login():
    """Открыть Terminal с `claude auth login` — кнопка в панели вместо команды руками.

    Файл .command, а не AppleScript: Terminal открывает такие файлы сам, без разрешения
    Automation и без Apple Events, которые приложение обещало слать только для фокуса
    вкладки. Сам вход идёт в Terminal и браузере, здесь только дверь к нему.
    """
    import subprocess

    claude = find_claude()
    # shutil.which отвечает относительным путём, если в PATH есть «.»; что запустит файл,
    # зависело бы от каталога, в котором Terminal его открыл.
    found = bool(claude) and os.path.isabs(claude)
    if found:
        body = f"exec {shlex.quote(claude)} auth login\n"
    else:
        # Окно Terminal с ошибкой «команда не найдена» закрылось бы раньше, чем человек его
        # прочтёт: read держит его открытым до нажатия клавиши.
        body = ("printf '%s\\n' "
                "'Claude Code CLI not found. Install it, then run: claude auth login'\n"
                "read -r -n 1\n")
    os.makedirs(ROOT, mode=SECURE_DIR, exist_ok=True)
    tmp = f"{CLAUDE_LOGIN_COMMAND}.{os.getpid()}.tmp"
    with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o700), "w") as fh:
        fh.write("#!/bin/bash\n" + body)
    os.replace(tmp, CLAUDE_LOGIN_COMMAND)
    try:
        subprocess.run(["/usr/bin/open", CLAUDE_LOGIN_COMMAND], check=False, timeout=30)
    except (subprocess.TimeoutExpired, OSError) as exc:
        return t("login.openfailed", e=type(exc).__name__, path=CLAUDE_LOGIN_COMMAND)
    return t("login.opened" if found else "login.missing")


# ──────────────────────────────────────────────────────────── лимиты по OAuth

# Тот же эндпоинт, которым /usage в самом Claude Code рисует свои проценты. statusLine-перехват
# остаётся вторым источником, но работает он только пока в терминале открыт CLI с живым TUI —
# у пользователя десктопного приложения лимиты через него не обновляются вообще. Опрос эндпоинта
# от сессий не зависит.
#
# Токен — тот, что Claude Code сам положил в Keychain. Он не печатается, не логируется и не
# уходит никуда, кроме api.anthropic.com. Чаще раза в 3 минуты спрашивать нельзя (community-
# консенсус: агрессивный rate limit), приложение ходит раз в 5.
#
# cedar_ember=1 просит в том же ответе блок накопленных сбросов. Параметр стоит в самой
# константе, а не дописывается к ней при запросе: на опрос приходится ровно один запрос, и
# второго адреса, который мог бы от него отстать, нет.
USAGE_URL = "https://api.anthropic.com/api/oauth/usage?cedar_ember=1"
KEYCHAIN_SERVICE = "Claude Code-credentials"
CREDENTIALS_FILE = os.path.join(CLAUDE, ".credentials.json")

# Несекретная половина той же записи: тариф и ступень лимитов для account.json либо отметка
# «запись есть, но не читается» для погашения сброса. Заполняет её oauth_token(), а не отдельная
# функция: второе чтение — это второй запуск `security` на каждый опрос, а вернуть всё одним
# значением нельзя — токен отсюда уходит только строкой и только в заголовок Authorization.
OAUTH_FACTS = {}


def oauth_token():
    """Access token Claude Code: Keychain на macOS, файл на Linux/Windows. None — не настроен."""
    import subprocess

    OAUTH_FACTS.clear()
    raw = ""
    try:
        raw = subprocess.run(
            # Абсолютный путь: через PATH первый попавшийся `security` получил бы токен.
            ["/usr/bin/security", "find-generic-password", "-s", KEYCHAIN_SERVICE, "-w"],
            capture_output=True, text=True, timeout=30,
        ).stdout.strip()
    except Exception:
        pass
    if not raw:
        try:
            with open(CREDENTIALS_FILE) as fh:
                raw = fh.read()
        except FileNotFoundError:
            return None
        except OSError:
            OAUTH_FACTS["unreadable"] = True
            return None
    try:
        parsed = json.loads(raw)
    except ValueError:
        parsed = None
    creds = parsed.get("claudeAiOauth", {}) if isinstance(parsed, dict) else None
    if not isinstance(creds, dict):
        OAUTH_FACTS["unreadable"] = True
        return None
    # expiresAt в миллисекундах; просроченный токен вернёт 401, но честнее не ходить вовсе —
    # CLI сам обновит запись при следующем запуске.
    expires = creds.get("expiresAt")
    if isinstance(expires, (int, float)) and expires / 1000 < time.time():
        return None
    token = creds.get("accessToken") or None
    if token:
        for key in ("subscriptionType", "rateLimitTier"):
            if isinstance(creds.get(key), str) and creds[key].strip():
                OAUTH_FACTS[key] = creds[key].strip()
    return token


def parse_reset(value):
    """resets_at приходит ISO-строкой с таймзоной; statusLine шлёт epoch. Наружу — epoch int."""
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        try:
            return int(value)
        except (ValueError, OverflowError):
            return None
    if isinstance(value, str):
        from datetime import datetime

        try:
            return int(datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp())
        except ValueError:
            return None
    return None


def usage_record(payload, now=None):
    """Ответ эндпоинта → limits.json той же формы, что пишет statusline.py.

    Поле там называется utilization, в statusLine — used_percentage; наружу всегда
    used_percentage и всегда int: Swift читает `as? Int`, и дробное значение молча
    выключило бы секцию лимитов при здоровом на вид файле.
    """
    # Эндпоинт недокументирован: сегодняшний словарь завтра может оказаться массивом или
    # строкой ошибки. Любая неожиданная форма — это «окон нет», не исключение: вызов стоит
    # в fetch_limits, чей контракт — молчать при любом сбое и не трогать прошлые цифры.
    if not isinstance(payload, dict):
        return None
    record = {"ts": int(now or time.time()), "source": "oauth"}
    for name, block in payload.items():
        if not isinstance(block, dict):
            continue
        # Окно с служебным именем затёрло бы штамп времени — и report() падал бы
        # на `time.time() - limits["ts"]` с TypeError.
        if name in ("ts", "source"):
            continue
        used = block.get("utilization", block.get("used_percentage"))
        if used is None:
            continue
        try:
            pct = int(round(float(used)))
        # OverflowError — это Infinity: json.loads пропускает голый Infinity/NaN-токен,
        # а round(inf) кидает именно его, и одно такое окно роняло бы весь разбор.
        except (TypeError, ValueError, OverflowError):
            continue
        record[name] = {
            "used_percentage": pct,
            "resets_at": parse_reset(block.get("resets_at")),
        }
    # Окно Fable эндпоинт отдаёт не верхним ключом, а элементом массива limits[] с
    # kind=weekly_scoped и scope.model.display_name="Fable" (поле percent, не utilization).
    # Наружу — под именем seven_day_fable, по образцу seven_day_opus: приложение и
    # report() читают один ключ, и верхнеуровневый seven_day_fable, если он однажды
    # появится, ляжет в ту же ячейку.
    scoped = scoped_model_window(payload.get("limits"), "fable")
    if scoped is not None and "seven_day_fable" not in record:
        record["seven_day_fable"] = scoped
    return record if len(record) > 2 else None


def scoped_model_window(limits, model):
    """Элемент limits[] с недельным окном модели → {used_percentage, resets_at} или None."""
    if not isinstance(limits, list):
        return None
    for entry in limits:
        if not isinstance(entry, dict) or entry.get("kind") != "weekly_scoped":
            continue
        scope = entry.get("scope") or {}
        name = ((scope.get("model") or {}).get("display_name") or "") if isinstance(scope, dict) else ""
        if not isinstance(name, str) or name.strip().lower() != model:
            continue
        try:
            pct = int(round(float(entry.get("percent"))))
        except (TypeError, ValueError, OverflowError):
            continue
        return {"used_percentage": pct, "resets_at": parse_reset(entry.get("resets_at"))}
    return None


def write_limits_status(state, detail=""):
    """Исход опроса для приложения: stdout скрипта оно не читает, а limits.json при сбое
    не меняется — без этого файла выход из аккаунта выглядел как «цифры не двигаются»."""
    write_json(LIMITS_STATUS, {"ts": int(time.time()), "provider": "claude",
                               "state": state, "detail": detail}, mode=SECURE_FILE)


# ── account.json: то, чего limits.json не вмещает
#
# У limits.json два писателя и закреплённая форма, поэтому тариф, e-mail, окна отдельных
# моделей, месячный расход и накопленные сбросы лежат рядом, в своём файле с одним писателем.
# Правила разбора перенесены из T3 Code (claudeResetCredits.ts, claudeUsageLimits.ts): окно
# «Usage» обязано показывать то же, что показывает он. В файл идут факты, подписи — дело Swift.

GRANT_ID = re.compile(r"[a-z0-9_-]{1,40}")
COMPLETE_TIMESTAMP = re.compile(
    r"(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(\.\d+)?(Z|[+-]\d{2}:\d{2})", re.ASCII)
# Порядок, в котором виды сбросов предлагаются человеку.
RESET_KINDS = ("session", "weekly", "fable", "full")
WEEK_MINUTES = 7 * 24 * 60


def account_path():
    """Сосед limits.json, а не файл от ROOT: тесты опроса подменяют именно LIMITS, и путь от
    ROOT увёл бы их запись в настоящий каталог состояния."""
    return os.path.join(os.path.dirname(LIMITS), "account.json")


def finite(value):
    """Число из чужого JSON, с которым можно считать: не bool, не NaN, не Infinity."""
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return False
    try:
        return math.isfinite(value)
    except OverflowError:  # целое длиннее float: json.loads такие пропускает
        return False


def clamp_percent(value):
    return float(max(0, min(100, value)))


def future_epoch(value, now):
    """Срок гранта → epoch-секунды, либо None, если это не полная будущая дата.

    Проверка формы идёт раньше разбора: `2026-10-01` разборщик прочёл бы как полночь, и грант
    с обрезанным сроком оказался бы живым. День сверяется с календарём отдельно — 30 февраля
    не должно тихо стать 2 марта.
    """
    match = COMPLETE_TIMESTAMP.fullmatch(value) if isinstance(value, str) else None
    if not match:
        return None
    year, month, day, hour, minute, second = (int(part) for part in match.group(1, 2, 3, 4, 5, 6))
    if not (1 <= month <= 12 and hour < 24 and minute < 60 and second < 60):
        return None
    zone = match.group(8)
    offset = 0 if zone == "Z" else int(zone[0] + "1") * (int(zone[1:3]) * 3600 + int(zone[4:6]) * 60)
    try:
        if not 1 <= day <= calendar.monthrange(year, month)[1]:
            return None
        moment = calendar.timegm((year, month, day, hour, minute, second)) - offset
    except (ValueError, OverflowError):
        return None
    return moment if moment + float(match.group(7) or 0) > now else None


def decoded_grant(raw):
    """Грант целиком в ожидаемой форме, либо None: полусломанный грант не предлагается вовсе."""
    if not isinstance(raw, dict):
        return None
    left = raw.get("resets_left")
    if not (isinstance(raw.get("id"), str) and GRANT_ID.fullmatch(raw["id"])
            and finite(left) and left >= 0 and left == int(left)):
        return None
    if not (raw.get("ends_at") is None or isinstance(raw["ends_at"], str)):
        return None
    if any(key in raw and not isinstance(raw[key], bool)
           for key in ("paused", "usable_now", "gives_back_weekly")):
        return None
    if "clears" in raw and not isinstance(raw["clears"], list):
        return None
    return raw


def grant_kind(grant):
    """Группировка самого Claude Code: грант, возвращающий недельный расход, — сброс Fable;
    иначе объявленный тип; иначе то, какие окна он очищает."""
    if grant.get("gives_back_weekly"):
        return "fable"
    if grant.get("type") in ("session", "weekly", "full"):
        return grant["type"]
    clears = grant.get("clears") or []
    session = "five_hour" in clears
    other = any(limit != "five_hour" for limit in clears)
    return "session" if session and not other else "weekly" if other and not session else "full"


def claude_reset_credits(block, now):
    """Блок cedar_ember → resetCredits, либо None, когда блок ничего не сообщает.

    Живой грант — не на паузе, годен сейчас и с будущим сроком (или без срока). Без живого
    гранта, на который указывает next_grant_id, тратить нечего, даже если гранты есть:
    availableCount 0 и никаких вариантов. Список options — единственное, что команда
    погашения согласится отправить (см. mcpbar_resets.py).
    """
    if not isinstance(block, dict) or not isinstance(block.get("eligible"), bool):
        return None
    grants, next_id = block.get("grants", []), block.get("next_grant_id")
    if not isinstance(grants, list) or not (next_id is None or isinstance(next_id, str)):
        return None
    if not block["eligible"]:
        return {"eligible": False, "availableCount": 0}
    live = [grant for grant in map(decoded_grant, grants)
            if grant and not grant.get("paused") and grant.get("usable_now")
            and (grant.get("ends_at") is None or future_epoch(grant["ends_at"], now) is not None)]
    upcoming = next((grant for grant in live if grant["id"] == next_id), None)
    if upcoming is None:
        return {"eligible": True, "availableCount": 0}

    def with_expiry(record, key, grant):
        if grant.get("ends_at") is not None:
            record[key] = future_epoch(grant["ends_at"], now)
        return record

    options = []
    for kind in RESET_KINDS:
        usable = [grant for grant in live if grant["resets_left"] > 0 and grant_kind(grant) == kind]
        if usable:
            options.append(with_expiry({
                "creditId": usable[0]["id"], "kind": kind,
                "availableCount": sum(int(grant["resets_left"]) for grant in usable)},
                "expiresAt", usable[0]))
    return with_expiry({"eligible": True,
                        "availableCount": sum(int(grant["resets_left"]) for grant in live),
                        "nextCreditId": upcoming["id"], "options": options},
                       "nextExpiresAt", upcoming)


def claude_extra_windows(limits):
    """Недельные окна отдельных моделей из limits[], кроме Fable: то живёт в limits.json."""
    windows = []
    for entry in limits if isinstance(limits, list) else ():
        if not isinstance(entry, dict) or entry.get("kind") != "weekly_scoped":
            continue
        scope = entry.get("scope")
        model = scope.get("model") if isinstance(scope, dict) else None
        name = model.get("display_name") if isinstance(model, dict) else None
        if not isinstance(name, str) or not name.strip() or not finite(entry.get("percent")):
            continue
        if name.strip().lower() == "fable":
            continue
        window = {"id": "seven_day_" + re.sub(r"[^a-z0-9]+", "_", name.lower()), "kind": "weekly",
                  "name": name, "usedPercent": clamp_percent(entry["percent"]),
                  "windowMinutes": WEEK_MINUTES}
        resets = parse_reset(entry.get("resets_at"))
        if resets is not None:
            window["resetsAt"] = resets
        windows.append(window)
    return windows


def claude_spend(payload):
    """Месячный расход сверх подписки → {enabled, usedPercent?, zeroCap}, либо None.

    Процент — отношение сумм в минорных единицах, когда валюта и масштаб совпадают: готовый
    spend.percent округлён, по нему не считаем. Иначе — extra_usage. У нулевого потолка
    процента нет вовсе, это отдельный признак.
    """
    spend, extra = payload.get("spend"), payload.get("extra_usage")
    if not isinstance(spend, dict) and not isinstance(extra, dict):
        return None
    spend = spend if isinstance(spend, dict) else {}
    extra = extra if isinstance(extra, dict) else {}

    def ratio(used, limit):
        if finite(used) and finite(limit) and used >= 0 and limit > 0:
            return clamp_percent(used / limit * 100)
        return None

    def money(value):
        return (isinstance(value, dict) and isinstance(value.get("currency"), str)
                and all(finite(value.get(key)) and value[key] >= 0 and value[key] == int(value[key])
                        for key in ("amount_minor", "exponent")))

    used, limit, percent = spend.get("used"), spend.get("limit"), None
    if (spend.get("enabled") is True and money(used) and money(limit)
            and used["currency"].strip() and used["currency"].strip() == limit["currency"].strip()
            and used["exponent"] == limit["exponent"]):
        percent = ratio(used["amount_minor"], limit["amount_minor"])
    extra_enabled = extra.get("is_enabled") is True
    if percent is None and extra_enabled:
        percent = ratio(extra.get("used_credits"), extra.get("monthly_limit"))
        if percent is None and finite(extra.get("utilization")) and extra["utilization"] >= 0:
            percent = clamp_percent(extra["utilization"])
    record = {"enabled": spend.get("enabled") is True or extra_enabled,
              "zeroCap": extra_enabled and finite(extra.get("monthly_limit")) and extra["monthly_limit"] == 0}
    if percent is not None:
        record["usedPercent"] = percent
    return record


def claude_account_record(payload, stamp, facts, config):
    """Ответ эндпоинта, несекретная половина записи входа и ~/.claude.json → account.json.

    Каждый ключ, кроме ts и provider, может отсутствовать: неизвестное не пишется вовсе.
    organizationUuid сюда не попадает — он нужен только адресу погашения и читается тогда же.
    """
    record = {"ts": stamp, "provider": "claude"}
    for key in ("subscriptionType", "rateLimitTier"):
        if key in facts:
            record[key] = facts[key]
    account = config.get("oauthAccount") if isinstance(config, dict) else None
    email = account.get("emailAddress") if isinstance(account, dict) else None
    if isinstance(email, str) and email.strip():
        record["email"] = email.strip()
    record["extraWindows"] = claude_extra_windows(payload.get("limits"))
    for key, value in (("spend", claude_spend(payload)),
                       ("resetCredits", claude_reset_credits(payload.get("cedar_ember"), stamp))):
        if value is not None:
            record[key] = value
    return record


def note_account_problem(path, exc):
    """Строка в problems.log рядом с несостоявшимся account.json: без неё пустое окно «Usage»
    при живых лимитах нечем объяснить. Только имя исключения — в его тексте бывают чужие данные."""
    try:
        log = os.path.join(os.path.dirname(path), "problems.log")
        with os.fdopen(os.open(log, os.O_WRONLY | os.O_APPEND | os.O_CREAT, SECURE_FILE), "a") as fh:
            fh.write(f"could not write {os.path.basename(path)}: {type(exc).__name__}\n")
    except OSError:
        pass


def write_account(payload, stamp, facts):
    """Вспомогательный шаг опроса: сбой здесь не имеет права уронить или задержать сам опрос —
    limits.json и его статус к этому моменту уже на диске, а прежний account.json остаётся."""
    try:
        record = claude_account_record(payload, stamp, facts, read_json(CONFIG))
        write_json(account_path(), record, mode=SECURE_FILE)
    except Exception as exc:  # noqa: BLE001 — дрейф формы ответа или диск: лимиты важнее
        note_account_problem(account_path(), exc)


def no_redirect_opener():
    """Открыватель запросов с токеном аккаунта: редиректы запрещены целиком.

    Стандартный обработчик urllib переносит Authorization на новый хост как есть (requests так
    не делает, urllib делает), поэтому одного 302 — от эндпоинта, прокси или будущего переезда
    API — хватило бы, чтобы токен аккаунта уехал чужому серверу. Проверять resp.geturl() после
    запроса поздно: заголовок уже ушёл.
    """
    import urllib.request

    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *args, **kwargs):
            return None

    return urllib.request.build_opener(NoRedirect)


def fetch_limits():
    """Один опрос: токен → эндпоинт → limits.json. Молчалив при любом сбое — прошлые
    цифры в файле лучше, чем затёртые ошибкой."""
    token = oauth_token()
    if not token:
        write_limits_status("no-login", "no token")
        return t("lim.notoken")
    facts = dict(OAUTH_FACTS)
    import urllib.request

    req = urllib.request.Request(USAGE_URL, headers={
        "Authorization": f"Bearer {token}",
        "anthropic-beta": "oauth-2025-04-20",
        "Content-Type": "application/json",
        # Без узнаваемого UA запросы попадают в агрессивно лимитируемую корзину.
        "User-Agent": "claude-control-bar (statusline companion)",
    })
    try:
        with no_redirect_opener().open(req, timeout=15) as resp:
            payload = json.loads(resp.read().decode("utf-8"))
        # Внутри try, а не после: разбор дрейфующего ответа — такой же сбой опроса, как сеть
        # или 401. Снаружи он однажды и стоял — и массив вместо объекта ронял весь скрипт.
        record = usage_record(payload)
    except Exception as exc:  # noqa: BLE001 — сеть, 401, редирект, JSON: файл не трогаем
        write_limits_status("failed", type(exc).__name__)
        return t("lim.failed", e=type(exc).__name__)
    if not record:
        write_limits_status("empty", "no windows")
        return t("lim.empty")
    write_json(LIMITS, record)
    # После limits.json, не до: «ok» рядом с прежними цифрами обещало бы свежесть, которой нет.
    write_limits_status("ok")
    write_account(payload, record["ts"], facts)
    windows = ", ".join(f"{k} {v['used_percentage']}%" for k, v in record.items()
                        if isinstance(v, dict))
    return t("lim.updated", w=windows)


# ──────────────────────────────────────────────────────────── Codex

# Лимиты Codex, его MCP-серверы и доверие к нашим хукам живут в mcpbar_codex.py. Импорт — в конце
# файла: модулю нужны помощники отсюда, и к тому моменту они уже все определены.


# ──────────────────────────────────────────────────────────── контекстное окно

WINDOW_CACHE = os.path.join(ROOT, "model-windows.json")
DEFAULT_WINDOW = 200_000

# Записи, по которым считать контекст нельзя: служебные ответы и прерванные ходы.
SKIP_TEXTS = {
    "[Request interrupted by user]",
    "[Request interrupted by user for tool use]",
    "No response requested.",
}


def scrape_model_windows():
    """Размеры окон живут в реестре моделей внутри бинаря CLI.

    Выскребаем один раз и кешируем: тогда обновление Claude Code не сломает расчёт.
    """
    claude = find_claude()
    if not claude:
        return {}
    try:
        with open(os.path.realpath(claude), "rb") as fh:
            blob = fh.read().decode("latin-1")
    except OSError:
        return {}
    found = {}
    for match in re.finditer(r'\{id:"(claude-[a-z0-9.\-]+)",family:"', blob):
        segment = blob[match.start() : match.start() + 1200]
        window = re.search(r"context:\{[^}]*?window:([0-9e.+]+)", segment)
        if window:
            found[match.group(1)] = int(float(window.group(1)))
    return found


def model_windows():
    cached = read_json(WINDOW_CACHE, {})
    # Наблюдения из statusLine (hooks/statusline.py) переживают пересборку таблицы: они точнее
    # выскребленного, потому что их назвала сама модель, которая только что ответила, и
    # добываются они дорого — только когда пользователь реально запустил эту модель в терминале.
    observed = cached.get("observed") or {}
    claude = find_claude()
    version = os.path.realpath(claude) if claude else ""
    # isinstance, не истинность: пустая таблица от сдвинувшегося паттерна — тоже результат.
    # Условие «непустая» после такого сдвига не выполнялось больше никогда, и каждый refresh
    # заново читал и декодировал весь бинарь CLI (сотни МБ, секунды, под замком проверки).
    # Наблюдения statusline.py в кеш дописывает сам statusline.py — прямо в models.
    if cached.get("version") == version and isinstance(cached.get("models"), dict):
        return cached["models"]
    # Таблица собирается на машине пользователя из его же установленного Claude Code.
    # Захардкоженного списка моделей здесь намеренно нет: он и устаревает с каждым
    # релизом, и не наше дело его публиковать. Пробелы закрывает правило ниже —
    # «наблюдение сильнее таблицы»: токенов больше окна, значит окно на самом деле больше.
    scraped = scrape_model_windows()
    # Перечитываем после выскребания, а не берём прочитанное до него: чтение бинаря идёт секундами,
    # и statusline.py за это время мог дописать новое наблюдение в тот же файл. Запись по старому
    # чтению его стирала.
    observed = read_json(WINDOW_CACHE, {}).get("observed") or observed
    models = {**scraped, **observed}
    write_json(WINDOW_CACHE, {"version": version, "models": models, "observed": observed})
    return models


FAMILIES = ("opus", "sonnet", "haiku", "fable", "mythos")


def family_of(model_id):
    return next((part for part in model_id.split("-") if part in FAMILIES), "")


def window_for(model_id, windows):
    """Размер окна и признак «знаем точно». Логика повторяет hooks/update.js — держать вместе.

    Таблица неполна не по недосмотру: транскрипт пишет имя обслужившей модели, а его в
    локальном реестре может не быть вовсе. Замер на Claude Code 2.1.205 — реестр знает
    claude-opus-4-8 и алиас opus на него, транскрипт говорит claude-opus-5, и такого имени
    в бинаре нет ни одного. Падение на дефолт 200k давало 77% там, где честные 15%, поэтому
    незнакомое имя берёт самое широкое окно своей же семьи: внутри семьи окно от поколения
    к поколению не сужалось ни разу. Это всё ещё догадка — отсюда второе значение.
    """
    mid = (model_id or "").lower()
    if "[1m]" in mid:
        return 1_000_000, True
    base = re.sub(r"-\d{8}$", "", mid)
    if base in windows:
        return windows[base], True
    family = family_of(base)
    kin = [w for name, w in windows.items() if family_of(name) == family]
    if family and kin:
        return max(kin), False
    return DEFAULT_WINDOW, False


def tail_lines(path, nbytes=2_000_000):
    size = os.path.getsize(path)
    with open(path, "rb") as fh:
        fh.seek(max(0, size - nbytes))
        chunk = fh.read()
    if size > nbytes:
        chunk = chunk.split(b"\n", 1)[-1]
    return chunk.split(b"\n")


CLAUDE_HISTORY_LIMIT = 50
CLAUDE_HISTORY_SCAN = 200
# Claude Code's own /resume list reads the same 64 KB at each end of a transcript.
CLAUDE_HISTORY_WINDOW = 65536
# How far into a transcript with no message in either window a message is searched for.
CLAUDE_HISTORY_PROBE = 16 * 1024 * 1024
CLAUDE_HISTORY_CLIENTS = {"cli": "cli", "claude-desktop": "app", "t3-code": "t3", "claude-vscode": "ide"}
CLAUDE_AUTOMATION = {"sdk-cli", "sdk-ts", "sdk-py"}
# Last one wins within a priority, the first priority present wins overall — the order Claude
# Code's /resume picker uses. The prompt fallback it adds after these is deliberately missing:
# the snapshot never holds what the user typed.
CLAUDE_TITLE_FIELDS = (("agent-name", "agentName"), ("custom-title", "customTitle"),
                       ("ai-title", "aiTitle"), ("summary", "summary"))
CLAUDE_SESSION_ID = re.compile(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")


def is_conversation_record(record):
    return record.get("type") in ("user", "assistant")


def json_records(lines):
    return [r for r in map(read_json_line, lines) if isinstance(r, dict)]


def transcript_ends(path):
    """Записи из начала и конца транскрипта, по окну с каждой стороны, в порядке файла.

    Если ни в одном окне нет сообщения — а у длинной служебной шапки или хвоста так бывает, —
    между ними добавляется первое сообщение из середины: без него живой разговор выглядел бы
    служебным файлом и пропадал из истории.
    """
    window = CLAUDE_HISTORY_WINDOW
    with open(path, "rb") as fh:
        size = fh.seek(0, os.SEEK_END)
        fh.seek(0)
        if size <= 2 * window:
            return json_records(fh.read(size).split(b"\n"))
        # Both reads stop at the size measured above: a session still writing must not stretch
        # the tail. The head's last line is cut by the window; the tail's first line is whole only
        # when the byte before the window ends a line.
        head = json_records(fh.read(window).split(b"\n")[:-1])
        fh.seek(size - window - 1)
        tail = json_records(fh.read(window + 1).split(b"\n")[1:])
        middle = []
        if not any(map(is_conversation_record, head + tail)):
            # From the top again, so the lines each window cut in half are searched too.
            fh.seek(0)
            limit = min(size - window, CLAUDE_HISTORY_PROBE)
            while fh.tell() < limit:
                line = fh.readline()
                # A cheap filter before parsing; spacing differs between JSON writers.
                if b'"user"' in line or b'"assistant"' in line:
                    record = read_json_line(line)
                    if isinstance(record, dict) and is_conversation_record(record):
                        middle = [record]
                        break
    return head + middle + tail


def claude_history_thread(path):
    session = os.path.splitext(os.path.basename(path))[0]
    if not CLAUDE_SESSION_ID.match(session):
        return None
    records = transcript_ends(path)

    def last(kind, field):
        found = [r.get(field) for r in records if r.get("type") == kind]
        found = [value for value in found if isinstance(value, str) and value.strip()]
        return found[-1] if found else None

    def first(field):
        return next((r[field] for r in records if isinstance(r.get(field), str) and r[field]), "")

    if not any(map(is_conversation_record, records)):
        return None
    entrypoint = first("entrypoint")
    if entrypoint in CLAUDE_AUTOMATION:
        return None
    name = next(filter(None, (last(kind, field) for kind, field in CLAUDE_TITLE_FIELDS)), "")
    branches = [r["gitBranch"] for r in records if isinstance(r.get("gitBranch"), str) and r["gitBranch"]]
    return {
        "id": session, "name": " ".join(name.split())[:200],
        "cwd": last("relocated", "relocatedCwd") or first("cwd"),
        "updatedAt": int(os.path.getmtime(path)),
        "branch": branches[-1] if branches else "",
        "source": CLAUDE_HISTORY_CLIENTS.get(entrypoint, ""),
    }


def fetch_claude_history():
    """Последние разговоры Claude Code для панели: только метаданные, без текста переписки.

    У Claude Code нет индекса разговоров, как `thread/list` у Codex, поэтому список собирается
    из самих транскриптов: самые свежие по mtime, от каждого только оба конца. Верхний уровень
    папок проекта — подагенты лежат глубже, а папки не с `-` в начале не закодированный cwd.
    """
    projects = os.path.join(CLAUDE, "projects")
    try:
        os.listdir(projects)
    except FileNotFoundError:
        pass  # no Claude Code transcripts yet: an empty history, not a failure
    candidates = []
    for path in glob.glob(os.path.join(glob.escape(projects), "-*", "*.jsonl")):
        if not CLAUDE_SESSION_ID.match(os.path.splitext(os.path.basename(path))[0]):
            continue
        try:
            candidates.append((os.path.getmtime(path), path))
        except OSError:
            continue
    candidates.sort(reverse=True)
    threads, seen, examined = [], set(), 0
    for _, path in candidates[:CLAUDE_HISTORY_SCAN]:
        if len(threads) == CLAUDE_HISTORY_LIMIT:
            break
        examined += 1
        try:
            thread = claude_history_thread(path)
        except OSError:
            continue
        # A session copied into a second project folder keeps its id; the newer copy wins.
        if thread and thread["id"] not in seen:
            seen.add(thread["id"])
            threads.append(thread)
    write_json(os.path.join(ROOT, "history.json"),
               {"threads": threads, "hasMore": examined < len(candidates)}, mode=SECURE_FILE)


def usable_assistant_record(record):
    if record.get("type") != "assistant" or record.get("isSidechain"):
        return False
    message = record.get("message") or {}
    if message.get("model") == "<synthetic>":
        return False
    blocks = message.get("content") or []
    if blocks and isinstance(blocks[0], dict):
        if blocks[0].get("text") in SKIP_TEXTS:
            return False
    return "input_tokens" in (message.get("usage") or {})


def context_of(transcript, windows):
    """Формула повторяет ту, что Claude Code отдаёт в statusLine.

    used% = clamp(round((input + cache_creation + cache_read) / window * 100), 0, 100).
    output_tokens в знаменатель НЕ входит. Сверено с живым payload: 55455 токенов → 28%.
    """
    try:
        lines = tail_lines(transcript)
    except OSError:
        return None
    for raw in reversed(lines):
        if b'"usage"' not in raw:
            continue
        record = read_json_line(raw)
        if not record or not usable_assistant_record(record):
            continue
        message = record["message"]
        usage = message["usage"]
        total = (
            usage["input_tokens"]
            + usage.get("cache_creation_input_tokens", 0)
            + usage.get("cache_read_input_tokens", 0)
        )
        window, exact = window_for(message.get("model", ""), windows)
        assumed = not exact
        if total > window:
            # Наблюдение противоречит таблице: столько токенов в окно 200k физически
            # не влезло бы. Значит сессия идёт в миллионном окне, а таблица отстала.
            # Честнее показать пересчёт с пометкой, чем упереться в фальшивые 100%.
            window = 1_000_000
            assumed = True
        return {
            "pct": max(0, min(100, round(total / window * 100))),
            "tokens": total,
            "window": window,
            "model": message.get("model"),
            "assumed": assumed,
        }
    return None


def live_sessions():
    """Сессии ведут Node-хуки; здесь их файлы только читаются — для текстового отчёта.

    Заполненность контекста хук считает сам на каждом событии. У сессии, открытой ещё
    до установки, её может не быть — такую добираем по транскрипту.

    Мёртвые записи здесь НЕ удаляются, хотя раньше удалялись: чистка теперь одна, в
    приложении (оно же следит за живостью по pid). Два уборщика на один каталог
    отнимали бы файл друг у друга посреди чтения.
    """
    windows = None
    out = []
    for path in glob.glob(os.path.join(SESSIONS, "*.json")):
        info = read_json(path, {})
        if not info:
            continue
        # Та же граница, что в session_cwds(): pid ≤ 0 сигналит группе и «жив» всегда.
        try:
            pid = int(info.get("pid"))
            if pid <= 0:
                continue
            os.kill(pid, 0)
        except (OSError, ValueError, TypeError):
            continue
        entry = {
            "id": (info.get("sessionId") or "")[:8],
            "project": info.get("project") or "",
            "entrypoint": info.get("entrypoint") or "",
            "ts": info.get("ts") or 0,
        }
        for key in ("pct", "tokens", "window", "model"):
            if info.get(key) is not None:
                entry[key] = info[key]
        transcript = info.get("transcript")
        if entry.get("pct") is None and transcript and os.path.exists(transcript):
            if windows is None:
                windows = model_windows()
            entry.update(context_of(transcript, windows) or {})
        out.append(entry)
    return sorted(out, key=lambda s: s.get("ts") or 0, reverse=True)


# ──────────────────────────────────────────────────────────── сборка состояния

def refresh():
    """Полная проверка — под межпроцессным замком, потому что путей к ней несколько.

    Приложение зовёт `mcpbar.py refresh` напрямую, есть `report --force` и `toggle --refresh`.
    Две проверки разом — это дважды поднятые пользовательские серверы и две записи mcp.json
    наперегонки, где побеждает последняя, а не самая свежая.

    Замок неблокирующий: раз проверка уже идёт, вторая ничего не добавит — честнее сразу
    вернуть последнюю картину, идущая проверка перепишет её через считанные секунды.
    flock отпускается закрытием дескриптора, то есть и при аварийном выходе процесса —
    протухший замок невозможен.
    """
    import fcntl

    secure_root()
    # Дескриптор нужен только под flock, содержимое файла не пишется вовсе. Взаимное
    # исключение — flock, не байты; выход из with отпускает замок в любом исходе.
    with os.fdopen(os.open(LOCK, os.O_WRONLY | os.O_CREAT, SECURE_FILE), "w") as fh:
        try:
            fcntl.flock(fh, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            return load_state()
        return _refresh_locked()


def _refresh_locked():
    servers, error = run_health_check()
    previous = load_state()

    # Проверка сорвалась (сеть, гонка двух запусков, занятый бинарь) — НЕ затирать
    # последнюю удачную картину пустотой: индикатор обнулялся бы на ровном месте.
    # Показываем прошлые данные и честно помечаем их устаревшими.
    if error and not servers and previous.get("servers"):
        stale = dict(previous)
        stale["error"] = error
        stale["stale_since"] = previous.get("checked_at", 0)
        write_json(STATE, stale)
        return stale

    config = read_json(CONFIG, {})
    local = set(config.get("mcpServers") or {})
    for entry in servers:
        entry["source"] = classify(entry["name"], local)

    # Серверы проектов живых сессий — тем же `claude mcp list`, но из каталога проекта:
    # общая проверка выше их не видит, её cwd закреплён на корне.
    #
    # Одно имя — одна строка, и это не упрощение: settings.json адресует сервер единственным
    # полем serverName, поэтому два тумблера на одно имя врали бы — выключение «db в alpha»
    # гасит db во всех проектах разом. Но состояния у одноимённых серверов разные, и зелёная
    # строка поверх упавшего сервера соседнего проекта — ровно та ложь, ради которой это
    # приложение и написано. Поэтому строка достаётся худшему состоянию, а имя проекта в ней
    # говорит, где именно смотреть.
    by_name = {s["name"]: s for s in servers}
    project_errors = []
    for cwd in project_cwds(session_cwds(), config):
        label = os.path.basename(cwd.rstrip("/")) or cwd
        found, failure = run_health_check(cwd=cwd)
        # Своя переменная, не общая: раньше здесь переиспользовалась `error` общей проверки,
        # и удачный следующий проект обнулял ошибку предыдущего — в меню не оставалось ни
        # упавшего проекта, ни строки «проверка не удалась».
        if failure:
            project_errors.append(f"{label}: {failure}")
            continue
        for entry in found:
            # «⏸ Pending approval» здесь значит именно то, что написано: Claude Code этот
            # сервер не поднял и ждёт ответа человека. Отличаем от своего pending («включён,
            # со следующей сессии») — совет у них противоположный.
            entry["needsApproval"] = entry["state"] == PENDING
            entry["project"] = label
            same_name = by_name.get(entry["name"])
            if same_name is None:
                entry["source"] = "project"
                by_name[entry["name"]] = entry
                servers.append(entry)
            elif SEVERITY.get(entry["state"], 0) > SEVERITY.get(same_name["state"], 0):
                same_name.update(state=entry["state"], status=entry["status"],
                                 project=label, needsApproval=entry["needsApproval"])

    # Строго после всех health-check'ов: каждый из них переписывает stderr-логи, из которых
    # берутся числа инструментов, — в том числе логи серверов проекта.
    attach_tools(servers)

    # Таблицу размеров окон держим свежей здесь, хотя сама она нужна не нам, а Node-хуку:
    # выскребается она из бинаря Claude Code (226 МБ) и в хуке, который срабатывает на
    # каждый вызов инструмента, такому месту не бывать. Кеш привязан к версии бинаря,
    # так что на деле это работа один раз за обновление Claude Code.
    model_windows()

    off = denied_servers()
    rules = denied_tools()
    known = {s["name"] for s in servers}
    # Выключенный сервер исчезает из вывода целиком, вместе со счётчиком инструментов.
    # Достаём его из прошлого состояния: иначе не видно ни как включить обратно,
    # ни сколько инструментов он вернёт в контекст.
    remembered = {s["name"]: s for s in previous.get("servers", [])}
    for name in off:
        if name in known:
            continue
        was = remembered.get(name, {})
        servers.append({
            "name": name, "target": was.get("target", ""), "status": t("server.off"),
            "state": OFF, "source": classify(name, local),
            "tools": was.get("tools"), "toolNames": was.get("toolNames", []),
            "toolPrefix": was.get("toolPrefix") or tool_prefix(name),
        })
    for entry in servers:
        entry["disabled"] = entry["name"] in off
        if entry["disabled"]:
            entry["state"] = OFF
        entry["deniedTools"] = [
            t for t in entry.get("toolNames", [])
            if tool_denied(rules, entry.get("toolPrefix") or entry["name"], t)
        ]

    # Кеш «нужна авторизация» не чистится сам: сервер мог с тех пор подняться,
    # и тогда он попадал в список дважды — и подключённым, и ждущим.
    listed = {s["name"] for s in servers}
    waiting = sorted(n for n in read_json(NEEDS_AUTH, {}) if n not in listed)

    data = {
        "checked_at": time.time(),
        "servers": servers,
        "auth": waiting,
        "sessions": live_sessions(),
        "limits": read_json(LIMITS, {}),
        "denyRules": rules,
    }
    # Ошибки проектов идут рядом с общей, а не вместо неё: общая значит «карты нет вообще»,
    # проектная — «вот этот проект не ответил», и вторая без имени проекта бесполезна.
    problems = ([error] if error else []) + project_errors
    if problems:
        # EPERM вперёд: Swift-меню узнаёт отказ в правах на сетевые тома по этой подстроке и
        # показывает под ошибкой строки «как починить»; при нескольких упавших проектах срез
        # ниже отрезал бы именно её. Сортировка стабильная — внутри групп порядок прежний.
        problems.sort(key=lambda p: "EPERM" not in p)
        # Предел тот же, что у одиночной ошибки: строка уходит в заголовок меню, и десяток
        # неответивших проектов растянул бы его на весь экран.
        data["error"] = "; ".join(problems)[:200]
    write_json(STATE, data)
    return data


def load_state():
    return read_json(STATE, {})


# ──────────────────────────────────────────────────────────── вывод

GLYPH = {OK: "●", FAILED: "✗", PENDING: "⏸", AUTH: "◌", OFF: "○", UNKNOWN: "·"}
COLOR = {OK: "32", FAILED: "31", PENDING: "33", AUTH: "33", OFF: "2", UNKNOWN: "2"}
GROUPS = ["user", "claude.ai", "plugin", "project"]


def report(force=False):
    data = load_state()
    if force or not data or time.time() - data.get("checked_at", 0) > TTL:
        data = refresh()
        # Пустой ответ — это «замок занят, а карты ещё не было»: первый запуск плюс идущая
        # параллельно проверка. Отчёт «0/0 серверов, проверено эпоху назад» звучал бы уверенно
        # и врал бы; честный ответ здесь один — проверка уже идёт.
        if not data:
            return t("check.running")

    tty = sys.stdout.isatty()
    paint = (lambda text, code: f"\x1b[{code}m{text}\x1b[0m") if tty else (lambda text, _: text)

    servers = data.get("servers", [])
    pending = data.get("auth", [])
    width = max([len(s["name"]) for s in servers] + [len(a) for a in pending] + [10])
    out = []

    for key in GROUPS:
        group = sorted(
            (s for s in servers if s.get("source") == key), key=lambda x: x["name"]
        )
        if not group:
            continue
        out.append(paint(t("group." + key), "1"))
        for server in group:
            # Через .get, а не по жёсткому индексу: состояние без значка роняло всю команду
            # KeyError'ом (так и появился unknown — у HTTP-сервера проекта). Теперь unknown
            # работает как запасной выход для любого будущего состояния, а не как запись,
            # которую надо не забыть добавить.
            state = server["state"]
            glyph = paint(GLYPH.get(state, GLYPH[UNKNOWN]), COLOR.get(state, COLOR[UNKNOWN]))
            count = server.get("tools")
            tools = (f"{count} {plural_tools(count)}"
                     if count is not None else t("tools.none")).rjust(10)
            muted = len(server.get("deniedTools") or [])
            note = ""
            if server["state"] == OFF:
                note = "   " + t("server.off")
            elif server["state"] != OK:
                note = f"   {server['status']}"
            elif muted:
                note = "   " + t("server.muted", n=muted)
            out.append(
                f"  {glyph} {server['name']:<{width}}  {paint(tools, '2')}{note}".rstrip())
        out.append("")

    if pending:
        out.append(paint(t("head.auth"), "1"))
        for name in pending:
            mark = paint(GLYPH[AUTH], COLOR[AUTH])
            out.append(f"  {mark} {name:<{width}}   {t('auth.hint')}")
        out.append("")

    measured = [s for s in data.get("sessions", []) if s.get("pct") is not None]
    if measured:
        out.append(paint(t("head.sessions"), "1"))
        for session in measured:
            label = session["project"] or session["id"]
            # .get: запись пишет Node-хук, и pct без tokens/window представим (перенос из
            # старой версии хука) — жёсткий индекс ронял KeyError'ом весь отчёт.
            spent = t("session.spent",
                      used=f"{session.get('tokens') or 0:,}".replace(",", " "),
                      total=f"{session.get('window') or 0:,}".replace(",", " "))
            context = t("session.context", pct=session["pct"])
            out.append(f"  {label:<{width}}  {context}  ({spent})")
        out.append("")

    limits = data.get("limits") or {}
    # The weekly Fable window is per model and arrives only on plans that have it; the app
    # reads the same key (Sources/Model/Limits.swift), so the two must not drift apart.
    windows = (("five_hour", t("limits.five")), ("seven_day", t("limits.seven")),
               ("seven_day_fable", t("limits.fable")))
    if any(limits.get(key) for key, _ in windows):
        out.append(paint(t("head.limits"), "1"))
        for key, label in windows:
            block = limits.get(key)
            if isinstance(block, dict) and block.get("used_percentage") is not None:
                out.append(f"  {label:<{width}}  {block['used_percentage']:>3}%")
        age = int(time.time() - (limits.get("ts") or 0)) // 60
        out.append(paint("  " + t("limits.age", n=age, src=limits.get("source", "?")), "2"))
        out.append("")

    if data.get("error"):
        out.append(paint(t("error.check", e=data["error"]), "31"))
        out.append("")

    visible = [s for s in servers if not s.get("disabled")]
    live = sum(1 for s in visible if s["state"] == OK)
    tools = sum(s.get("tools") or 0 for s in visible)
    summary = t("summary", live=live, total=len(visible),
                tools=tools, word=plural_tools(tools))
    disabled = len(servers) - len(visible)
    if disabled:
        summary += t("summary.off", n=disabled)
    if pending:
        summary += t("summary.auth", n=len(pending))
    out.append(paint(summary, "32" if live == len(visible) else "31"))
    out.append(paint(t("checked", n=int(time.time() - data.get("checked_at", 0))), "2"))
    return "\n".join(out)


def doctor():
    claude = find_claude()
    checks = [
        (t("doc.binary"), claude or t("doc.missing")),
        (t("doc.settings"), SETTINGS if os.path.exists(SETTINGS) else t("doc.nofile")),
        (t("doc.state"), STATE if os.path.exists(STATE) else t("doc.nostate")),
        (t("doc.sessions"), str(len(glob.glob(os.path.join(SESSIONS, "*.json"))))),
        (t("doc.off"), str(len(denied_servers()))),
        (t("doc.rules"), str(len(denied_tools()))),
        (t("doc.windows"), str(len(model_windows()))),
        (t("doc.codex"), codex.newest_rollout() or t("doc.nofile")),
        (t("doc.codexmcp"), str(len((read_json(codex.CODEX_MCP, {}) or {}).get("servers") or []))
         if os.path.exists(codex.CODEX_MCP) else t("doc.nofile")),
        (t("doc.codexhooks"),
         str((read_json(codex.CODEX_HOOKS, {}) or {}).get("untrusted", 0))
         if os.path.exists(codex.CODEX_HOOKS) else t("doc.nofile")),
        (t("lang"), LANG),
    ]
    width = max(len(name) for name, _ in checks) + 2
    return "\n".join(f"{name:<{width}} {value}" for name, value in checks)


# ──────────────────────────────────────────────────────────── точка входа

def flag_value(argv, flag):
    try:
        return argv[argv.index(flag) + 1]
    except (ValueError, IndexError):
        return ""


def refused(exc, rest):
    # mcp.json пересчитывается и при отказе: меню уже показало оптимистичную догадку, и
    # именно перечитанный файл её отменяет. Причина — в stderr и код 2: приложение выводит
    # stderr бэкенда в лог только при ненулевом выходе.
    refresh() if "--refresh" in rest else patch_state_after_toggle()
    print("refused: %s" % exc, file=sys.stderr)
    return 2


def main(argv):
    command = argv[0] if argv else "report"
    rest = argv[1:]

    if command == "refresh":
        refresh()
    elif command == "report":
        print(report(force="--force" in rest))
    elif command == "doctor":
        print(doctor())
    elif command == "limits":
        print(fetch_limits())
    elif command == "claude-login":
        print(claude_login())
    elif command == "usage":
        # Импорт по требованию: история расхода и погашение сбросов нужны одной команде из
        # многих, а платить за разбор их модулей каждому refresh незачем.
        import mcpbar_usage

        return mcpbar_usage.command(rest)
    elif command in ("claude-reset-credit", "codex-reset-credit"):
        import mcpbar_resets

        return mcpbar_resets.command(command, rest)
    elif command == "codex-limits":
        print(codex.fetch_codex_limits())
    elif command == "antigravity-limits":
        # Импорт по требованию, как у usage: запуск agy и разбор его ответа нужны одной команде.
        import mcpbar_antigravity

        return mcpbar_antigravity.command(rest)
    elif command == "grok-limits":
        # Импорт по требованию, как у antigravity-limits: запуск grok нужен одной команде.
        import mcpbar_grok

        return mcpbar_grok.command(rest)
    elif command == "opencode-limits":
        # Тоже по требованию: sqlite и сетевой код нужны только этой команде.
        import mcpbar_opencode

        return mcpbar_opencode.command(rest)
    elif command == "codex-attention":
        print(codex.fetch_codex_attention())
    elif command == "claude-history":
        try:
            fetch_claude_history()
        except OSError:
            print("Could not refresh Claude history", file=sys.stderr)
            return 1
    elif command == "codex-history":
        try:
            codex.fetch_codex_history()
        except OSError:
            print("Could not save Codex history", file=sys.stderr)
            return 1
    elif command == "codex-hooks":
        # Причина — в stderr и код 2, как у переключателей: приложение не читает stdout, а
        # stderr пишет в лог только при ненулевом выходе, и по коду кнопка Approve узнаёт,
        # что Codex не ответил.
        try:
            print(codex.approve_codex_hooks() if rest[:1] == ["approve"]
                  else codex.fetch_codex_hooks())
        except Refused as exc:
            print(f"refused: {exc}", file=sys.stderr)
            return 2
    elif command == "codex-mcp":
        # Своё слово после команды, как у statusline: три действия над одним файлом, и
        # отдельные команды верхнего уровня для них читались бы как отдельные подсистемы.
        verb = rest[0] if rest else ""
        target = next((a for a in rest[1:] if not a.startswith("--")), "")
        turn_off = "--off" in rest
        if verb == "refresh":
            print(codex.refresh_codex_mcp())
        elif verb == "toggle-server":
            if not target:
                print(__doc__)
                return 1
            try:
                changed = codex.toggle_codex_server(target, turn_off)
            except Refused as exc:
                print(f"refused: {exc}", file=sys.stderr)
                return 2
            # Перечитываем у Codex, а не правим свой файл руками: состояние сервера после
            # записи — его ответ, не наша догадка.
            codex.refresh_codex_mcp()
            print("changed" if changed else "unchanged")
        elif verb == "toggle-tool":
            server = flag_value(rest, "--server")
            tool = flag_value(rest, "--tool")
            if not server or not tool:
                print(__doc__)
                return 1
            try:
                changed = codex.toggle_codex_tool(server, tool, turn_off)
            except Refused as exc:
                print(f"refused: {exc}", file=sys.stderr)
                return 2
            if changed:
                codex.refresh_codex_mcp()
            print("changed" if changed else "unchanged")
        else:
            print(__doc__)
            return 1
    elif command == "statusline":
        if "--install" in rest:
            print(statusline_install())
        elif "--uninstall" in rest:
            said = statusline_uninstall()
            print(said)
            # Not restored: uninstall.js must not report the app as safe to remove.
            if said == t("sl.busy"):
                return 1
        elif "--heal" in rest:
            print(statusline_heal())
        else:
            current, ours = statusline_state()
            print(t("sl.on" if ours else "sl.off")
                  + "\n" + t("sl.current", cmd=current or t("sl.unset")))
    elif command in ("toggle-server", "toggle-tool"):
        turn_off = "--off" in rest
        # Первое не-флаговое слово, а не rest[0]: `toggle-tool --off` без цели писал бы
        # правило "--off" прямо в permissions.deny, а пустой rest ронял IndexError.
        target = next((a for a in rest if not a.startswith("--")), "")
        if command == "toggle-server":
            if not target:
                print(__doc__)
                return 1
            try:
                changed = toggle_server(target, turn_off)
            except Refused as exc:
                return refused(exc, rest)
        else:
            # Приложение присылает и готовое правило (первым словом), и сервер с инструментом
            # по отдельности. Правило нужно старым сборкам скрипта, пара — этой: только здесь
            # известно, какими буквами Claude Code зовёт инструмент, и правило из отображаемого
            # имени сервера не запрещало ничего.
            server, tool = flag_value(rest, "--server"), flag_value(rest, "--tool")
            if server and tool:
                rule, stale = rule_for_tool(server, tool)
            elif target.startswith("mcp__"):
                rule, stale = target, ()
            else:
                print(__doc__)
                return 1
            try:
                changed = toggle_tool(rule, turn_off, stale)
            except Refused as exc:
                return refused(exc, rest)
        # Меню ждёт мгновенного отклика, поэтому по умолчанию только пересчёт признаков.
        # Полная проверка — по явному --refresh.
        refresh() if "--refresh" in rest else patch_state_after_toggle()
        print("changed" if changed else "unchanged")
    else:
        print(__doc__)
        return 1
    return 0


import mcpbar_codex as codex  # noqa: E402  (см. «Codex» выше)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
