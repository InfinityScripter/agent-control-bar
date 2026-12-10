#!/usr/bin/env python3
"""Grok-половина mcpbar.py: лимит плана из `grok usage --json` (Grok Build CLI от xAI).

Отдельный модуль, а не отдельный скрипт: команда приходит через `mcpbar.py grok-limits`, запись
файлов и разбор сроков берутся оттуда же, запуск процесса — общий с Antigravity (`run_cli`).
Импортируется лениво, только своей командой. `ROOT` читается как `core.ROOT` в момент вызова:
тесты подменяют корень на модуле mcpbar.

Лимит печатает сам grok: его фоновая служба ходит в xAI под собственным входом. Запросов в xAI
модуль не делает.

Успешный ответ снят вживую 09.12.2026: `{"status": "ok", "plan": "Team", "period": "monthly",
"usedPercent": 100.0, "resetsAt": "2026-12-17T13:10:31Z", "payAsYouGo": {"mode": "disabled"},
"partialFailure": null}`. Остальные значения `status`, второй период (`weekly`) и слова отказов
взяты из строк и встроенной справки того же бинаря — вживую их никто не видел. Поэтому разбор
строгий: любое отклонение формы — это `invalid_reply`, а прежние цифры остаются на диске со
своим возрастом.

Grok Build, вошедший через Cursor (запись `cursor::session` в `~/.grok/auth.json`), тратит план
Cursor, а у того два пула: модели Cursor (Grok, Composer, Auto) и остальные (Claude, GPT,
Gemini). `grok usage` печатает только их общий процент — 100, когда исчерпан один пул из двух.
Поэтому после успешного ответа grok модуль спрашивает пулы у Cursor тем же запросом, что T3 Code
(`GetCurrentPeriodUsage`), с токеном этого входа, и рисует два окна вместо одного. Вход Grok
Build — учётная запись другой программы; владелец разрешил читать её явно и только на чтение
(09.12.2026). Берётся один токен доступа: он живёт в памяти процесса и уходит одним заголовком на
api2.cursor.sh — к своему же издателю. refresh-токен не используется, файл не меняется и не
копируется. Ответ Cursor снят вживую 10.12.2026: `planUsage` с `autoPercentUsed` 0,
`apiPercentUsed` 100 и `totalPercentUsed` 100, границы цикла — миллисекунды эпохи строкой.

На диск попадают проценты, срок сброса, длина цикла, имя периода, очищенное имя плана и
категория исхода. Текст, который напечатал grok или вернул Cursor, — никогда.
"""

import json
import math
import os
import re
import shutil
import time
import urllib.request

import mcpbar as core
from mcpbar import HOME, SECURE_DIR, SECURE_FILE, WEEK_MINUTES, finite, future_epoch, write_json
from mcpbar_antigravity import AGY_STDOUT_LIMIT, agy_json, clean_name, run_cli

GROK_CANDIDATES = (os.path.join(HOME, ".local", "bin", "grok"), "/opt/homebrew/bin/grok", "/usr/local/bin/grok")
# Живой ответ занял 5 с. Вчетверо больше хватает медленной сети, а вместе с двумя паузами на
# остановку это всё ещё впятеро меньше BackendCommand.deadline (120 с): иначе приложение
# остановило бы сам mcpbar.py, и статус этого опроса не был бы записан вовсе.
GROK_TIMEOUT = 20
# Категории, которые могут лечь в `detail`. Swift подбирает фразу по каждой из них; новое слово
# здесь без фразы там покажется общим «check failed».
FAILED_DETAILS = ("not_signed_in", "unsupported", "service_unavailable", "timeout", "no_billing_data",
                  "partial", "invalid_reply", "not_installed", "cli_error")
EMPTY_DETAILS = ("managed_by_team", "api_key", "model_endpoint", "self_metered")

# Значения `status`, при которых у этого входа личного лимита плана нет вовсе: лимитами ведает
# команда, вход по API-ключу, своя точка моделей или собственный учёт. Категория берётся из этой
# таблицы, а не из слова grok: в файл статуса попадает только заранее известная строка.
NO_PLAN_LIMIT = {"managedByTeam": "managed_by_team", "apiKey": "api_key",
                 "modelEndpoint": "model_endpoint", "selfMetered": "self_metered"}
# Период → (имя плитки, длительность окна в минутах или None, дальше скольких секунд от опроса
# срок сброса уже не срок этого окна). В месяце от 28 до 31 дня, а ответ не говорит, сколько в
# этом: неверная длительность дала бы неверный темп в панели, пропущенная — только отсутствие
# подписи. Горизонт — длина периода и день запаса на часы: сброс в 9999 году панель показала бы
# как есть и никогда не сочла бы окно закончившимся, а без срока она честно не датирует цифру.
DAY = 24 * 60 * 60
PERIODS = {"weekly": ("Weekly", WEEK_MINUTES, 8 * DAY), "monthly": ("Monthly", None, 32 * DAY)}
OTHER_PERIOD = ("Plan", None, 366 * DAY)
# Слово периода становится `kind` плитки: только то, что не может оказаться e-mail или фразой.
PERIOD_WORD = re.compile(r"[A-Za-z0-9._-]{1,32}", re.ASCII)

GROK_AUTH = os.path.join(HOME, ".grok", "auth.json")
CURSOR_SESSION = "cursor::session"
CURSOR_USAGE_URL = "https://api2.cursor.sh/aiserver.v1.DashboardService/GetCurrentPeriodUsage"
# Один запрос: вместе с grok и паузами на его остановку это всё ещё вдвое ниже
# BackendCommand.deadline (120 с).
CURSOR_TIMEOUT = 10
AUTH_LIMIT = 1 << 20
REPLY_LIMIT = 1 << 16
# Токен — печатные ASCII без пробелов (живой — 568 знаков). На переводе строки urllib поднимает
# исключение, в тексте которого стоит весь заголовок, то есть сам токен.
TOKEN_SHAPE = re.compile(r"[\x21-\x7e]{1,8192}")
# Граница цикла — миллисекунды эпохи, у Cursor строкой. 16 цифр — дальше 2286 года: длиннее не срок.
EPOCH_MS = re.compile(r"[0-9]{1,16}", re.ASCII)
# Пулы в порядке и с именами T3 Code. Общий процент при обоих пулах — не третий лимит: T3 его тоже
# не рисует, как и строки Cursor с ключом API в этом приложении.
POOLS = (("autoPercentUsed", "Cursor models"), ("apiPercentUsed", "Other models"))

# Порядок важен: «background service can't report usage yet» — это служба, которая отвечает, но
# слишком стара, и совет «запустите Grok» был бы неправдой. Общее упоминание фоновой службы
# поэтому проверяется последним.
FAILURE_PHRASES = (
    ("not_signed_in", ("not signed in", "authentication required", "login has expired")),
    # Лимит плана из шелла этот grok не отдаёт: служба не используется (shell route) или стара.
    ("unsupported", ("can't show your plan's usage here yet", "can't report usage yet")),
    ("timeout", ("timed out reading usage",)),
    # Служба не запущена, не поднялась или не ответила: grok называет её в каждой такой ошибке.
    ("service_unavailable", ("background service",)),
)


def grok_root():
    return os.path.join(core.ROOT, "grok")


def find_grok():
    """Путь к `grok` или "". Приложение запускает скрипт без PATH шелла, а установщик кладёт grok
    в ~/.local/bin, поэтому известные места проверяются раньше PATH."""
    for path in GROK_CANDIDATES:
        if os.path.isfile(path) and os.access(path, os.X_OK):
            return path
    return shutil.which("grok") or ""


def classify_grok_failure(text):
    # Типографский апостроф приводится к прямому: фразы ниже записаны с прямым.
    lowered = text.lower().replace("’", "'")
    for category, phrases in FAILURE_PHRASES:
        if any(phrase in lowered for phrase in phrases):
            return category
    return "cli_error"


def whole_percent(used):
    return max(0, min(100, int(math.floor(used + 0.5))))


def grok_limits_record(root, now):
    """Корень ответа `grok usage --json` → (запись limits.json или None, state, detail)."""
    invalid = (None, "failed", "invalid_reply")
    status = root.get("status") if isinstance(root, dict) else None
    if not isinstance(status, str):
        return invalid
    if status in NO_PLAN_LIMIT:
        return None, "empty", NO_PLAN_LIMIT[status]
    # «Данных нет» — не «лимита нет»: прежние цифры остаются со своим возрастом.
    if status == "noBillingData":
        return None, "failed", "no_billing_data"
    if status != "ok":
        return invalid
    # Ответ, который сам говорит, что часть не загрузилась, за свой процент не ручается, а какая
    # именно часть — неизвестно: формы непустого `partialFailure` никто не видел. Ноль вместо
    # настоящих 100 % хуже прежней цифры со своим возрастом, поэтому такой ответ не пишется.
    partial = root.get("partialFailure")
    if partial is not None and partial is not False:
        return None, "failed", "partial"
    period, used = root.get("period"), root.get("usedPercent")
    if not (isinstance(period, str) and PERIOD_WORD.fullmatch(period) and finite(used)):
        return invalid
    name, minutes, horizon = PERIODS.get(period, OTHER_PERIOD)
    window = {"kind": period, "name": name, "used_percentage": whole_percent(used)}
    resets = future_epoch(root.get("resetsAt"), now)
    if resets is not None and resets <= now + horizon:
        window["resets_at"] = resets
    if minutes is not None:
        window["window_minutes"] = minutes
    record = {"ts": now, "source": "grok-usage"}
    plan = clean_name(root.get("plan"), "")
    if plan:
        record["plan"] = plan
    record["windows"] = [window]
    return record, "ok", ""


def grok_outcome(binary):
    """Один опрос grok → (запись или None, state, detail); detail — только категория."""
    try:
        code, stdout, stderr = run_cli([binary, "usage", "--json"], GROK_TIMEOUT)
    except OSError:
        return None, "failed", "cli_error"
    if code is None:
        return None, "failed", "timeout"
    if code != 0:
        # При отказе grok пишет причину в stderr и ничего не печатает в stdout.
        return None, "failed", classify_grok_failure(stderr.decode("utf-8", "replace"))
    if len(stdout) > AGY_STDOUT_LIMIT:
        return None, "failed", "invalid_reply"
    now = int(time.time())
    record, state, detail = grok_limits_record(agy_json(stdout), now)
    return (with_cursor_pools(record, now) if state == "ok" else record), state, detail


def cursor_session_token():
    """Токен входа grok через Cursor или None. Файл только читается: освежать токен и переписывать
    файл — дело самого grok."""
    try:
        with open(GROK_AUTH, "rb") as fh:
            raw = fh.read(AUTH_LIMIT + 1)
        root = json.loads(raw.decode("utf-8")) if len(raw) <= AUTH_LIMIT else None
    except (OSError, ValueError, RecursionError):
        return None
    session = root.get(CURSOR_SESSION) if isinstance(root, dict) else None
    token = session.get("key") if isinstance(session, dict) else None
    return token if isinstance(token, str) and TOKEN_SHAPE.fullmatch(token) else None


def ask_cursor_usage(token, opener):
    """Один запрос пулов → тело ответа или None.

    Наружу не выходит ни одно исключение и ни одна его строка: urllib и http.client цитируют в
    текстах ошибок адрес и заголовки, а в заголовке — токен.
    """
    try:
        request = urllib.request.Request(CURSOR_USAGE_URL, data=b"{}", method="POST", headers={
            "Authorization": "Bearer " + token,
            "Content-Type": "application/json",
            "Accept": "application/json",
            # Протокол Connect и тип клиента — те, что шлют сам Cursor CLI и T3 Code; имя — своё.
            "Connect-Protocol-Version": "1",
            "X-Cursor-Client-Type": "cli",
            "User-Agent": core.LIMITS_USER_AGENT,
        })
        with opener.open(request, timeout=CURSOR_TIMEOUT) as reply:
            return reply.read(REPLY_LIMIT + 1) if reply.status == 200 else None
    except Exception:  # noqa: BLE001 — 401, сеть, TLS, отказанный редирект: пулы просто не уточняются
        return None


def epoch_seconds(value):
    """Граница цикла из ответа Cursor (миллисекунды строкой или числом) → секунды или None."""
    if isinstance(value, str) and EPOCH_MS.fullmatch(value):
        value = int(value)
    return value / 1000 if finite(value) and value > 0 else None


def cursor_pool_windows(body, now):
    """Ответ Cursor → два окна пулов или None, если в ответе нет обоих процентов.

    Срок сброса — конец расчётного цикла, длина окна — сам цикл: Cursor называет обе границы,
    поэтому, в отличие от месяца grok, у пулов есть и темп. Срок дальше месячного горизонта и цикл
    длиннее него не пишутся — те же правила, что у месячного периода grok.
    """
    if body is None or len(body) > REPLY_LIMIT:
        return None
    try:
        root = json.loads(body.decode("utf-8"))
    except (ValueError, RecursionError):
        return None
    usage = root.get("planUsage") if isinstance(root, dict) else None
    if not (isinstance(usage, dict) and all(finite(usage.get(field)) for field, _ in POOLS)):
        return None
    horizon = PERIODS["monthly"][2]
    end, start = epoch_seconds(root.get("billingCycleEnd")), epoch_seconds(root.get("billingCycleStart"))
    timing = {}
    if end is not None and now < end <= now + horizon:
        timing["resets_at"] = int(end)
        if start is not None and start <= now and end - start <= horizon:
            timing["window_minutes"] = int(round((end - start) / 60))
    return [dict({"kind": field, "name": name, "used_percentage": whole_percent(usage[field])}, **timing)
            for field, name in POOLS]


def with_cursor_pools(record, now):
    """Успешная запись grok → она же с двумя пулами вместо общего процента, если grok вошёл через
    Cursor и Cursor назвал оба пула; иначе запись как есть.

    Шаг вспомогательный: без него опрос только беднее. Поэтому никакой его сбой — нет входа, 401,
    сеть, другая форма ответа, даже неожиданное исключение — не меняет исход опроса.
    """
    try:
        token = cursor_session_token()
        if token is None:
            return record
        windows = cursor_pool_windows(ask_cursor_usage(token, core.no_redirect_opener()), now)
    except Exception:  # noqa: BLE001 — текст исключения может цитировать токен, он не нужен
        return record
    return record if windows is None else dict(record, source="cursor-dashboard", windows=windows)


def fetch_grok_limits():
    """Опрос grok → grok/limits.json и grok/limits-status.json; итог одной строкой."""
    binary = find_grok()
    record, state, detail = grok_outcome(binary) if binary else (None, "failed", "not_installed")
    folder = grok_root()
    # Оба каталога руками: makedirs с mode закрывает только последний в пути, и на свежей машине
    # ~/.claude/control-bar остался бы открытым группе staff.
    for directory in (core.ROOT, folder):
        os.makedirs(directory, mode=SECURE_DIR, exist_ok=True)
    limits = os.path.join(folder, "limits.json")
    if state == "ok":
        write_json(limits, record, mode=SECURE_FILE)
    elif state == "empty":
        # Полный ответ «лимита плана у этого входа нет» делает прежнюю полоску ложью. При сбое
        # файл не трогается вовсе.
        try:
            os.remove(limits)
        except FileNotFoundError:
            pass
    write_json(os.path.join(folder, "limits-status.json"),
               {"ts": int(time.time()), "provider": "grok", "state": state, "detail": detail},
               mode=SECURE_FILE)
    return f"{state} {detail}".strip()


def command(argv):
    """`mcpbar.py grok-limits`. Код 0 при любом исходе опроса: исход лежит в limits-status.json,
    а ненулевой код spawnBackend пишет в лог — «grok не установлен» попадал бы туда при каждой
    проверке."""
    print(fetch_grok_limits())
    return 0
