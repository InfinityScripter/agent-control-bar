#!/usr/bin/env python3
"""Grok-половина mcpbar.py: лимит плана из `grok usage --json` (Grok Build CLI от xAI).

Отдельный модуль, а не отдельный скрипт: команда приходит через `mcpbar.py grok-limits`, запись
файлов и разбор сроков берутся оттуда же, запуск процесса — общий с Antigravity (`run_cli`).
Импортируется лениво, только своей командой. `ROOT` читается как `core.ROOT` в момент вызова:
тесты подменяют корень на модуле mcpbar.

Лимит печатает сам grok: его фоновая служба ходит в xAI под собственным входом. Поэтому
`~/.grok/auth.json` здесь не читается и запросов в xAI модуль не делает.

Успешный ответ снят вживую 09.12.2026: `{"status": "ok", "plan": "Team", "period": "monthly",
"usedPercent": 100.0, "resetsAt": "2026-12-17T13:10:31Z", "payAsYouGo": {"mode": "disabled"},
"partialFailure": null}`. Остальные значения `status`, второй период (`weekly`) и слова отказов
взяты из строк и встроенной справки того же бинаря — вживую их никто не видел. Поэтому разбор
строгий: любое отклонение формы — это `invalid_reply`, а прежние цифры остаются на диске со
своим возрастом.

На диск попадают процент, срок сброса, имя периода, очищенное имя плана и категория исхода.
Текст, который напечатал grok, — никогда.
"""

import math
import os
import re
import shutil
import time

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
    window = {"kind": period, "name": name,
              "used_percentage": max(0, min(100, int(math.floor(used + 0.5))))}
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
    return grok_limits_record(agy_json(stdout), int(time.time()))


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
