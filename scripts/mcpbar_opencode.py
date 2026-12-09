#!/usr/bin/env python3
"""OpenCode-половина mcpbar.py: лимиты подписки OpenCode Go с opencode.ai.

Отдельный модуль, а не отдельный скрипт: команда приходит через `mcpbar.py opencode-limits`,
запись файлов, открыватель без редиректов и разбор сроков берутся оттуда же. Импортируется
лениво, только своей командой. `ROOT` и `HOME` читаются как `core.ROOT` и `core.HOME` в момент
вызова: тесты подменяют их на модуле mcpbar.

У `opencode` нет команды, которая печатает лимиты, поэтому путь тот же, что у T3 Code
(provider-opencode, usageLimits.ts): взять ключ API, который OpenCode сам положил на диск, и
спросить с ним `GET https://opencode.ai/zen/go/v1/usage`. Ключ — учётная запись другой
программы; владелец разрешил читать его явно и только на чтение. Он живёт в памяти процесса и
уходит одним заголовком запроса на opencode.ai — ни в файл, ни в вывод, ни в аргументы процесса,
ни в текст исключения он не попадает.

Ответ эндпоинта вживую ещё никто из нас не видел: схема взята из T3. Поэтому разбор строгий —
любое отклонение формы это `invalid_reply`, а прежние цифры остаются на диске со своим возрастом.
"""

import contextlib
import json
import math
import os
import re
import socket
import sqlite3
import time
import urllib.error
import urllib.parse
import urllib.request

import mcpbar as core
from mcpbar import SECURE_DIR, SECURE_FILE, finite, future_epoch, write_json

USAGE_URL = "https://opencode.ai/zen/go/v1/usage"
# Своё имя, а не имя OpenCode: сервис вправе знать, кто его спрашивает.
USER_AGENT = "agent-control-bar (limits companion)"
# Ключей не больше трёх, на каждый один запрос: вместе это сильно ниже BackendCommand.deadline
# (120 с). Иначе приложение остановило бы сам mcpbar.py, и статус опроса не был бы записан.
USAGE_TIMEOUT = 10
REPLY_LIMIT = 1 << 16
AUTH_LIMIT = 1 << 20
# Базу в это время может писать сам OpenCode. Ждать его незачем: следующий опрос придёт сам.
DB_BUSY_SECONDS = 0.1
# Ключ — печатные ASCII без пробелов. Строку с переводом строки urllib отвергает исключением,
# в тексте которого стоит весь заголовок, то есть сам ключ.
KEY_SHAPE = re.compile(r"[\x21-\x7e]{1,512}")
# Допуск на расхождение часов Мака и сервера, когда срок сброса сверяется с длиной окна.
RESET_SLACK = 10 * 60
TIMEOUTS = (socket.timeout, TimeoutError)
DAY = 24 * 60 * 60
# Поле ответа, kind, имя плитки, длительность окна в минутах и дальше скольких секунд от опроса
# срок сброса уже не срок этого окна — три окна, как у T3. У месячного длительности нет:
# календарный месяц не одной длины. Но он не длиннее 31 дня, поэтому горизонт у него тот же, что
# у месячного периода Grok (mcpbar_grok.PERIODS), — 32 дня: сброс в 9999 году панель показала бы
# как есть и никогда не сочла бы окно закончившимся.
WINDOWS = (("rolling", "session", "Session", 300, 300 * 60),
           ("weekly", "weekly", "Weekly", 7 * 24 * 60, 7 * DAY),
           ("monthly", "monthly", "Monthly", None, 32 * DAY))
# Категории, которые могут лечь в `detail`. Swift подбирает фразу по каждой из них; новое слово
# здесь без фразы там покажется общим «check failed».
FAILED_DETAILS = ("not_signed_in", "timeout", "network", "invalid_reply", "http_error", "key_unreadable")
EMPTY_DETAILS = ("no_key", "no_subscription")

# Запрос T3: по одной самой свежей включённой записи на интеграцию. `active IS NOT 0`, а не
# `= 1`: запись без флага тоже считается.
CREDENTIAL_QUERY = ("SELECT value FROM credential WHERE integration_id = ? AND active IS NOT 0 "
                    "ORDER BY active DESC, time_created DESC, id DESC LIMIT 1")
# Порядок T3: ключ консоли раньше ключа Go.
CREDENTIAL_INTEGRATIONS = ("opencode", "opencode-go")


def opencode_data_dir(environ=None):
    """Каталог данных OpenCode: `$XDG_DATA_HOME/opencode`, иначе `~/.local/share/opencode`.

    Других переменных окружения модуль не читает, хотя T3 берёт из них и сам ключ
    (OPENCODE_API_KEY, OPENCODE_AUTH_CONTENT): разрешение дано на ключ, который OpenCode хранит
    на диске, а у приложения, запущенного из Dock, окружения шелла всё равно нет.
    """
    environ = os.environ if environ is None else environ
    data_home = environ.get("XDG_DATA_HOME", "")
    if not os.path.isabs(data_home):
        data_home = os.path.join(core.HOME, ".local", "share")
    return os.path.join(data_home, "opencode")


def usable_key(value):
    """Ключ без краевых пробелов, либо "", если это не строка, годная в заголовок."""
    key = value.strip() if isinstance(value, str) else ""
    return key if KEY_SHAPE.fullmatch(key) else ""


def auth_file_key(data_dir):
    """Ключ Go из `auth.json` → (ключ или "", файл есть, но прочитать его нельзя).

    Ключ — запись `opencode-go` вида {type: "api", key}. Файла нет или в нём нет такой записи —
    это «ключа нет». А файл, который не открылся, не JSON-объект или больше предела, мог держать
    ключ: назвать это «ключа нет» значило бы стереть цифры и спрятать OpenCode из-за сбоя чтения.
    """
    try:
        with open(os.path.join(data_dir, "auth.json"), "rb") as fh:
            raw = fh.read(AUTH_LIMIT + 1)
    except FileNotFoundError:
        return "", False
    except OSError:
        return "", True
    try:
        root = json.loads(raw.decode("utf-8")) if len(raw) <= AUTH_LIMIT else None
    except (ValueError, RecursionError):
        root = None
    if not isinstance(root, dict):
        return "", True
    entry = root.get("opencode-go")
    if not (isinstance(entry, dict) and entry.get("type") == "api"):
        return "", False
    return usable_key(entry.get("key")), False


def console_server(value):
    """Выдан ли ключ консолью opencode.ai. Ключ другого сервера на opencode.ai не отправляется."""
    if not isinstance(value, str):
        return False
    try:
        parts = urllib.parse.urlsplit(value)
        return (parts.scheme == "https" and parts.hostname == "opencode.ai"
                and parts.port in (None, 443) and parts.path.rstrip("/") == "/console")
    except ValueError:
        return False


def credential_key(value):
    """Ключ из значения строки `credential`: JSON {type: "key", key, metadata?}. Иначе ""."""
    try:
        stored = json.loads(value) if isinstance(value, str) else None
    except (ValueError, RecursionError):
        return ""
    if not (isinstance(stored, dict) and stored.get("type") == "key"):
        return ""
    metadata = stored.get("metadata")
    if metadata is not None and not isinstance(metadata, dict):
        return ""
    server = metadata.get("server") if metadata else None
    if server is not None and not console_server(server):
        return ""
    return usable_key(stored.get("key"))


def database_keys(data_dir):
    """Ключи из таблицы `credential` в `opencode.db`, в порядке T3 → (ключи, база есть, но не
    прочиталась).

    База чужая, поэтому `mode=ro`: SQLite не пишет в саму базу, в её `-wal` и не создаёт
    отсутствующих файлов. Пока база в режиме WAL и рядом лежит её `-shm`, читатель всё же
    отмечается в нём (метки чтения, заголовок индекса), поэтому байты `-shm` меняться могут — так
    делает любой читатель WAL-базы, и тест это фиксирует. Базу в режиме WAL, рядом с которой нет
    её `-wal` и `-shm`, системный SQLite (3.51) так не открывает вовсе: создать их значило бы
    писать в чужой каталог. `immutable=1` не годится — SQLite тогда не берёт блокировок, а
    OpenCode в это время может писать; копия базы положила бы ключи на диск ещё раз.

    Нет таблицы `credential` — база другой схемы, честное «ключей нет». Любой другой сбой у
    существующей базы (занята дольше 0,1 с, битая, WAL без своих файлов, нет прав) — «не
    прочиталась»: ключ в ней, может быть, есть. Путь экранируется: `?` или `#` в имени каталога
    иначе стали бы параметрами URI.
    """
    path = os.path.join(data_dir, "opencode.db")
    uri = "file:" + urllib.parse.quote(path) + "?mode=ro"
    try:
        with contextlib.closing(sqlite3.connect(uri, uri=True, timeout=DB_BUSY_SECONDS)) as connection:
            rows = [connection.execute(CREDENTIAL_QUERY, (integration,)).fetchone()
                    for integration in CREDENTIAL_INTEGRATIONS]
    except sqlite3.Error as exc:
        other_schema = str(exc).startswith("no such table")
        return [], not other_schema and os.path.exists(path)
    return [credential_key(row[0]) if row else "" for row in rows], False


def stored_keys(data_dir):
    """Все найденные ключи без повторов, сначала из базы, потом из `auth.json` — порядок T3, и
    не прочиталось ли одно из мест, где ключ мог быть."""
    database, database_unreadable = database_keys(data_dir)
    auth_key, auth_unreadable = auth_file_key(data_dir)
    keys = []
    for key in database + [auth_key]:
        if key and key not in keys:
            keys.append(key)
    return keys, database_unreadable or auth_unreadable


def ask_usage(key, opener):
    """Один запрос с одним ключом → (код HTTP, тело, "") либо (None, b"", категория сбоя связи).

    Наружу не выходит ни одно исключение и ни одна его строка: urllib и http.client цитируют в
    текстах ошибок адрес и заголовки, а в заголовке — ключ.
    """
    try:
        request = urllib.request.Request(USAGE_URL, headers={
            "Authorization": "Bearer " + key,
            "Accept": "application/json",
            "User-Agent": USER_AGENT,
        })
        with opener.open(request, timeout=USAGE_TIMEOUT) as reply:
            return reply.status, reply.read(REPLY_LIMIT + 1), ""
    except urllib.error.HTTPError as exc:
        return exc.code, b"", ""
    except Exception as exc:  # noqa: BLE001 — сеть, TLS, прокси: наружу идёт только категория
        timed_out = isinstance(exc, TIMEOUTS) or isinstance(getattr(exc, "reason", None), TIMEOUTS)
        return None, b"", "timeout" if timed_out else "network"


def opencode_limits_record(body, now):
    """Тело ответа → (запись limits.json или None, state, detail)."""
    invalid = (None, "failed", "invalid_reply")
    if len(body) > REPLY_LIMIT:
        return invalid
    try:
        root = json.loads(body.decode("utf-8"))
    except (ValueError, RecursionError):
        return invalid
    usage = root.get("usage") if isinstance(root, dict) else None
    if not isinstance(usage, dict):
        return invalid
    windows = []
    for field, kind, name, minutes, horizon in WINDOWS:
        block = usage.get(field)
        # Схема T3 требует все три окна, число в `percent` и строку в `resetsAt`. Ответ без любого
        # из них — другая схема: угадывать по её остаткам значило бы рисовать чужие цифры.
        if not (isinstance(block, dict) and finite(block.get("percent"))
                and isinstance(block.get("resetsAt"), str)):
            return invalid
        used = max(0.0, min(100.0, block["percent"]))
        window = {"kind": kind, "name": name, "used_percentage": int(math.floor(used + 0.5))}
        resets = future_epoch(block["resetsAt"], now)
        # Сброс дальше, чем длится само окно, правдой быть не может, а панель считает по нему
        # темп. Пропущенный срок — только отсутствие подписи, поэтому сомнительный не пишется.
        if resets is not None and resets <= now + horizon + RESET_SLACK:
            window["resets_at"] = resets
        if minutes is not None:
            window["window_minutes"] = minutes
        windows.append(window)
    return {"ts": now, "source": "opencode-go", "windows": windows}, "ok", ""


def opencode_outcome(data_dir, now):
    """Один опрос → (запись или None, state, detail); detail — только категория."""
    keys, unreadable = stored_keys(data_dir)
    if not keys:
        # Место, где ключ мог быть, не прочиталось: «ключа нет» удалило бы цифры, а ключ, может
        # быть, на месте. Найденный ключ, напротив, спрашивается, как бы ни кончилось чтение другого.
        return (None, "failed", "key_unreadable") if unreadable else (None, "empty", "no_key")
    opener = core.no_redirect_opener()
    forbidden = False
    for key in keys:
        code, body, detail = ask_usage(key, opener)
        # Как у T3: 401 и 403 значат «этот ключ не подошёл», и пробуется следующий.
        if code not in (401, 403):
            break
        forbidden = forbidden or code == 403
    else:
        # 403 — ключ узнан, подписки Go на нём нет (T3 считает это «не поддерживается»). Одни
        # 401 — все ключи устарели: это лечится входом в OpenCode, цифры пока остаются.
        return (None, "empty", "no_subscription") if forbidden else (None, "failed", "not_signed_in")
    if code is None:
        return None, "failed", detail
    if not 200 <= code < 300:
        return None, "failed", "http_error"
    return opencode_limits_record(body, now)


def fetch_opencode_limits():
    """Опрос → opencode/limits.json и opencode/limits-status.json; итог одной строкой."""
    record, state, detail = opencode_outcome(opencode_data_dir(), int(time.time()))
    folder = os.path.join(core.ROOT, "opencode")
    # Оба каталога руками: makedirs с mode закрывает только последний в пути, и на свежей машине
    # ~/.claude/control-bar остался бы открытым группе staff.
    for directory in (core.ROOT, folder):
        os.makedirs(directory, mode=SECURE_DIR, exist_ok=True)
    limits = os.path.join(folder, "limits.json")
    if state == "ok":
        write_json(limits, record, mode=SECURE_FILE)
    elif state == "empty":
        # Ключа нет или подписки на нём нет: прежние полоски стали бы ложью, обновить их нечем.
        # При сбое файл не трогается вовсе — те же правила, что у Antigravity.
        try:
            os.remove(limits)
        except FileNotFoundError:
            pass
    write_json(os.path.join(folder, "limits-status.json"),
               {"ts": int(time.time()), "provider": "opencode", "state": state, "detail": detail},
               mode=SECURE_FILE)
    return f"{state} {detail}".strip()


def command(argv):
    """`mcpbar.py opencode-limits`. Код 0 при любом исходе опроса: исход лежит в
    limits-status.json, а ненулевой код spawnBackend пишет в лог — «подписки нет» попадало бы
    туда при каждом опросе."""
    print(fetch_opencode_limits())
    return 0
