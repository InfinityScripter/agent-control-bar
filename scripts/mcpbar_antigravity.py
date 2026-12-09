#!/usr/bin/env python3
"""Antigravity-половина mcpbar.py: квота аккаунта из `agy usage --json`.

Отдельный модуль, а не отдельный скрипт: команда приходит через `mcpbar.py antigravity-limits`,
запись файлов и разбор сроков берутся оттуда же. Импортируется лениво, только своей командой.
`ROOT` читается как `core.ROOT` в момент вызова: тесты подменяют корень на модуле mcpbar.

Схема ответа восстановлена по бинарю agy 1.5.27 (json-теги printmode.quotaJSON); успешного
ответа вживую ещё никто не видел. Поэтому разбор строгий: любое отклонение формы — это
`invalid_reply`, а прежние цифры остаются на диске со своим возрастом.

На диск попадают проценты, сроки сброса, длительность окна, очищенные имена корзин и категория
исхода. Текст, который напечатал agy, — никогда: в его выводе бывает e-mail аккаунта.
"""

import json
import math
import os
import re
import shutil
import signal
import subprocess
import tempfile
import time
import unicodedata

import mcpbar as core
from mcpbar import HOME, SECURE_DIR, SECURE_FILE, WEEK_MINUTES, finite, future_epoch, write_json

AGY_CANDIDATES = (os.path.join(HOME, ".local", "bin", "agy"), "/opt/homebrew/bin/agy", "/usr/local/bin/agy")
# Вместе с двумя паузами на остановку — сильно ниже BackendCommand.deadline (120 с). Иначе
# приложение остановило бы сам mcpbar.py, и статус этого опроса не был бы записан вовсе.
# Но длиннее собственного ожидания agy на вход в Google (около 30 с): при 30 мы останавливали
# его за миг до того, как он напишет, почему не дождался.
AGY_TIMEOUT = 45
AGY_KILL_GRACE = 2
AGY_STDOUT_LIMIT = 1 << 20
AGY_STDERR_LIMIT = 4096
NAME_LIMIT = 40
KIND_LIMIT = 64
# Категории, которые могут лечь в `detail`. Swift подбирает фразу по каждой из них; новое слово
# здесь без фразы там покажется общим «check failed».
FAILED_DETAILS = ("region_unavailable", "ineligible", "not_signed_in", "no_license", "no_quota",
                  "backend_unavailable", "unsupported_auth", "timeout", "invalid_reply",
                  "not_installed", "cli_error")
EMPTY_DETAILS = ("no_windows", "amount_only")

# Порядок важен: отказ по региону дословно содержит и «Eligibility check failed», и
# «not eligible», а человеку нужна причина, которую он не может исправить сам, — регион.
FAILURE_PHRASES = (
    ("region_unavailable", ("not currently available in your location", "not available in your location",
                            "not available in your region", "not available in your country")),
    ("unsupported_auth", ("account quota and ai credits",)),
    ("ineligible", ("eligibility check failed", "not eligible")),
    ("not_signed_in", ("authentication failed", "not logged in", "not signed in", "please sign in",
                       "please log in", "login required")),
    ("no_license", ("valid license", "permission_denied")),
    ("no_quota", ("no quota summary is available",)),
    ("backend_unavailable", ("quota backend is unavailable",)),
    # agy сам ждёт сервер Google около 30 с и сдаётся этой фразой — даже когда вход давно
    # выполнен и не ответила только сеть. Совет «войдите заново» был бы здесь неправдой.
    ("timeout", ("timed out waiting for authentication",)),
)

BUCKET_ID = re.compile(r"[A-Za-z0-9._:-]{1,64}", re.ASCII)
GO_DURATION = re.compile(r"(?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s)?", re.ASCII)
ISO_DURATION = re.compile(r"P(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?)?", re.ASCII)
PLAIN_DURATION = re.compile(r"(\d+)\s*(m|mins?|minutes?|h|hrs?|hours?|d|days?|w|wks?|weeks?)", re.ASCII)
UNIT_MINUTES = {"m": 1, "h": 60, "d": 24 * 60, "w": 7 * 24 * 60}

# Правила подписи перенесены из T3 Code (antigravityUsageLimits.ts, summaryWindows): он читает те
# же корзины у того же сервиса Google и называет плитку семейством моделей и длиной окна, а не
# именем корзины. Приставки id идут от длинной к короткой: `gemini-argon-…` — тоже `gemini-…`.
# У Argon и Carbon слово семейства — запасное: первым идёт имя группы из ответа.
FAMILY_PREFIXES = (("gemini-argon-", "Gemini Argon", True), ("gemini-carbon-", "Gemini Carbon", True),
                   ("gemini-", "Gemini", False), ("3p-", "Claude & GPT (shared)", False))
WINDOW_SUFFIXES = {300: " · 5-hour", WEEK_MINUTES: " · Weekly"}
# Сколько секунд срок сброса может отличаться от «запрос + длина окна», чтобы считаться сроком
# нетронутой квоты, — допуск T3 Code.
UNTOUCHED_RESET_SLACK = 60


def antigravity_root():
    return os.path.join(core.ROOT, "antigravity")


def find_agy():
    """Путь к `agy` или "". Приложение запускает скрипт без PATH шелла, а установщик кладёт agy
    в ~/.local/bin, поэтому известные места проверяются раньше PATH."""
    for path in AGY_CANDIDATES:
        if os.path.isfile(path) and os.access(path, os.X_OK):
            return path
    return shutil.which("agy") or ""


def run_cli(argv, timeout):
    """Один запуск чужого CLI → (код выхода или None при таймауте, stdout, stderr). Общий для
    `agy usage` и `grok usage` (mcpbar_grok.py): остановка группы и сбор вывода у них одни.

    Вывод собирается во временные файлы, а не в пайпы: потомок, который унаследовал stdout и
    живёт дольше родителя, держал бы чтение пайпа до своего конца. Файлы безымянные и исчезают
    при закрытии — напечатанное нигде не остаётся.
    """
    with tempfile.TemporaryFile() as out, tempfile.TemporaryFile() as err:
        process = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=out, stderr=err,
                                   start_new_session=True)
        try:
            code = process.wait(timeout)
        except subprocess.TimeoutExpired:
            # Своя группа процессов (start_new_session) позволяет остановить и потомков. После
            # обычного выхода группу не трогаем: у agy в ней может идти автообновление, у grok —
            # его фоновая служба.
            for stop in (signal.SIGTERM, signal.SIGKILL):
                try:
                    os.killpg(process.pid, stop)
                # PermissionError — так macOS отвечает, когда в группе остались одни зомби: лидера
                # wait уже подобрал, потомка launchd ещё нет. Группа своя, чужих в ней нет.
                except (ProcessLookupError, PermissionError):
                    pass
                try:
                    process.wait(AGY_KILL_GRACE)
                except subprocess.TimeoutExpired:
                    pass
            return None, b"", b""
        out.seek(0)
        # Хвост, а не начало: причину CLI печатает последней, после любых предупреждений.
        err.seek(max(0, os.fstat(err.fileno()).st_size - AGY_STDERR_LIMIT))
        return code, out.read(AGY_STDOUT_LIMIT + 1), err.read(AGY_STDERR_LIMIT)


def run_agy_usage(binary, timeout=None):
    """Один запуск `agy usage --json`. AGY_TIMEOUT читается при вызове: тесты его подменяют."""
    return run_cli([binary, "--log-file", os.devnull, "usage", "--json"],
                   AGY_TIMEOUT if timeout is None else timeout)


def agy_json(stdout):
    """Корень JSON из stdout или None. Перед ответом может стоять строка спиннера, поэтому
    запасной вариант — последняя непустая строка."""
    text = stdout.decode("utf-8", "replace").strip()
    lines = [line for line in text.splitlines() if line.strip()]
    for candidate in (text, lines[-1] if lines else ""):
        try:
            return json.loads(candidate)
        except (ValueError, RecursionError):
            continue
    return None


def agy_error(stdout):
    """Строковое поле `error` из JSON-ответа, или "": agy кладёт туда причину отказа."""
    root = agy_json(stdout) if len(stdout) <= AGY_STDOUT_LIMIT else None
    error = root.get("error") if isinstance(root, dict) else None
    return error if isinstance(error, str) else ""


def classify_agy_failure(text):
    lowered = text.lower()
    for category, phrases in FAILURE_PHRASES:
        if any(phrase in lowered for phrase in phrases):
            return category
    return "cli_error"


def parse_agy_usage(stdout):
    """`command.data` успешного ответа на `usage`, или None, если форма не та."""
    if len(stdout) > AGY_STDOUT_LIMIT:
        return None
    root = agy_json(stdout)
    if not (isinstance(root, dict) and root.get("status") == "SUCCESS"):
        return None
    command = root.get("command")
    if not (isinstance(command, dict) and command.get("name") == "usage"):
        return None
    data = command.get("data")
    # Report.Data у agy — interface{}: при другом пути сериализации он приходит строкой с JSON.
    if isinstance(data, str):
        try:
            data = json.loads(data)
        except (ValueError, RecursionError):
            return None
    # `in`, а не get(): ключ `groups` agy пишет всегда ([] или null, когда квот нет), поэтому ответ
    # без него — другая схема и читается как invalid_reply, а не как «квот нет».
    if not (isinstance(data, dict) and "groups" in data and isinstance(data["groups"], (list, type(None)))):
        return None
    return data


def window_minutes(value):
    """Длительность окна в минутах, только когда формат однозначен; иначе None.

    Формат поля `window` у agy не подтверждён. Неверная длительность дала бы неверный темп в
    панели, а пропущенная — только отсутствие подписи, поэтому `90s` и `Weekly` дают None.
    `5h` и `weekly` — значения, которые сервис отдаёт T3 Code; остальные формы — на случай, если
    agy печатает длительность по-своему.
    """
    if not isinstance(value, str):
        return None
    if value == "weekly":
        return WEEK_MINUTES
    go = GO_DURATION.fullmatch(value)
    iso = ISO_DURATION.fullmatch(value)
    plain = PLAIN_DURATION.fullmatch(value.lower())
    if go:
        hours, minutes, seconds = (int(part or 0) for part in go.groups())
        total = 0 if seconds else hours * 60 + minutes
    elif iso:
        days, hours, minutes = (int(part or 0) for part in iso.groups())
        total = days * 24 * 60 + hours * 60 + minutes
    elif plain:
        total = int(plain.group(1)) * UNIT_MINUTES[plain.group(2)[0]]
    else:
        total = 0
    return total if total > 0 else None


def clean_name(value, fallback):
    """Имя корзины для плитки: без управляющих символов, в одну строку, не длиннее NAME_LIMIT.

    Имя с `@` целиком заменяется запасным: это может быть e-mail аккаунта, а файл лежит на диске.
    """
    if not isinstance(value, str):
        return fallback
    text = " ".join("".join(" " if unicodedata.category(ch).startswith("C") else ch for ch in value).split())
    if not text or "@" in text:
        return fallback
    return text[:NAME_LIMIT].rstrip()


def family_title(bucket_id, group_name, minutes):
    """Подпись плитки по правилу T3 Code — «Gemini · 5-hour», «Claude & GPT (shared) · Weekly» —
    или None: семейство по приставке id не узнано либо окно не пятичасовое и не недельное."""
    suffix = WINDOW_SUFFIXES.get(minutes)
    if suffix is None or not isinstance(bucket_id, str):
        return None
    for prefix, family, group_first in FAMILY_PREFIXES:
        if bucket_id.startswith(prefix):
            # Режется семейство, а не подпись целиком: без хвоста две плитки одного семейства
            # отличались бы только цифрой.
            return ((group_first and group_name) or family)[:NAME_LIMIT - len(suffix)].rstrip() + suffix
    return None


def antigravity_limits_record(data, now):
    """`command.data` → (запись limits.json или None, state, detail). Окна идут в порядке сервера.

    `now` — момент сразу после выхода agy. Он же служит «временем запроса» для срока нетронутой
    квоты: когда внутри своего запуска agy спрашивает сервис, снаружи не видно, но ответ он
    печатает последним, а до запроса может ждать вход в Google около 30 с — начало запуска
    съело бы половину минутного допуска.
    """
    invalid = (None, "failed", "invalid_reply")
    # Ключи `groups` и `buckets` agy пишет всегда (без omitempty), а в каждой корзине — ровно одну
    # из двух цифр. Их отсутствие — другая схема: «квот нет» здесь удалило бы прежние цифры.
    if not (isinstance(data, dict) and "groups" in data):
        return invalid
    groups = data["groups"]
    if groups is None:
        groups = []
    if not isinstance(groups, list):
        return invalid
    windows, kinds, names, amounts = [], set(), set(), 0
    for group in groups:
        if not (isinstance(group, dict) and "buckets" in group):
            return invalid
        buckets = group["buckets"]
        if buckets is None:
            continue
        if not isinstance(buckets, list):
            return invalid
        group_name = clean_name(group.get("name"), "")
        for bucket in buckets:
            if not isinstance(bucket, dict):
                return invalid
            if bucket.get("disabled") is True:
                continue
            if "remaining_fraction" not in bucket and not finite(bucket.get("remaining_amount")):
                return invalid
            fraction = bucket.get("remaining_fraction")
            # remaining_fraction — расширенный float32 (0.800000011920929): границы с допуском.
            # Значение вне них — корзина, которую нельзя нарисовать, а не другая схема.
            if not (finite(fraction) and -1e-6 <= fraction <= 1 + 1e-6):
                if finite(bucket.get("remaining_amount")):
                    amounts += 1
                continue
            name = clean_name(bucket.get("name"), "Quota")
            raw_id = bucket.get("id")
            if isinstance(raw_id, str) and BUCKET_ID.fullmatch(raw_id):
                kind = raw_id
            else:
                slug = re.sub(r"[^a-z0-9]+", "-", f"{group_name} {name}".lower()).strip("-")
                kind = slug[:KIND_LIMIT].rstrip("-") or "bucket"
            minutes = window_minutes(bucket.get("window"))
            # Вторая корзина того же семейства и окна остаётся под своим именем: оно говорит,
            # чем она отличается, а «Gemini · 5-hour 2» — нет.
            title = family_title(raw_id, group_name, minutes)
            if title is not None and title not in names:
                name = title
            # Swift держит плитку по kind, а заголовок плитки — её id: повтор любого из них
            # склеил бы две квоты в одну.
            base, number = kind, 2
            while kind in kinds:
                kind, number = f"{base}#{number}", number + 1
            if name in names and group_name:
                name = f"{group_name} · {name}"
            base, number = name, 2
            while name in names:
                name, number = f"{base} {number}", number + 1
            kinds.add(kind)
            names.add(name)
            window = {"kind": kind, "name": name,
                      "used_percentage": max(0, min(100, int(math.floor((1 - fraction) * 100 + 0.5))))}
            resets = future_epoch(bucket.get("reset_time"), now)
            # Правило T3 Code: у квоты, которую ещё не трогали, окно не начато, и срок приходит как
            # «сейчас + длина окна». Он сдвигался бы с каждой проверкой, а панель вечно считала бы
            # до него. Корзине с описанием T3 Code срок оставляет — так же и здесь. Пустая строка —
            # тоже «описания нет»: сервис пустое поле не присылает, а agy на Go мог бы допечатать "".
            untouched = (fraction >= 1 - 1e-6 and minutes is not None and resets is not None
                         and not bucket.get("description")
                         and abs(resets - now - minutes * 60) <= UNTOUCHED_RESET_SLACK)
            if resets is not None and not untouched:
                window["resets_at"] = resets
            if minutes is not None:
                window["window_minutes"] = minutes
            windows.append(window)
    if windows:
        return {"ts": now, "source": "agy-usage", "windows": windows}, "ok", ""
    return None, "empty", "amount_only" if amounts else "no_windows"


def agy_outcome(binary):
    """Один опрос agy → (запись или None, state, detail); detail — только категория."""
    try:
        code, stdout, stderr = run_agy_usage(binary)
    except OSError:
        return None, "failed", "cli_error"
    if code is None:
        return None, "failed", "timeout"
    if code == 0:
        data = parse_agy_usage(stdout)
        if data is not None:
            return antigravity_limits_record(data, int(time.time()))
        # Код 0 без разбираемого ответа: узнанная причина в `error` — это отказ, всё остальное —
        # ответ, который приложение не умеет читать.
        category = classify_agy_failure(agy_error(stdout))
        return None, "failed", "invalid_reply" if category == "cli_error" else category
    return None, "failed", classify_agy_failure(stderr.decode("utf-8", "replace") + "\n" + agy_error(stdout))


def fetch_antigravity_limits():
    """Опрос agy → antigravity/limits.json и antigravity/limits-status.json; итог одной строкой."""
    binary = find_agy()
    record, state, detail = agy_outcome(binary) if binary else (None, "failed", "not_installed")
    folder = antigravity_root()
    # Оба каталога руками: makedirs с mode закрывает только последний в пути, и на свежей машине
    # ~/.claude/control-bar остался бы открытым группе staff.
    for directory in (core.ROOT, folder):
        os.makedirs(directory, mode=SECURE_DIR, exist_ok=True)
    limits = os.path.join(folder, "limits.json")
    if state == "ok":
        write_json(limits, record, mode=SECURE_FILE)
    elif state == "empty":
        # Полный ответ без процентных окон делает прежние полоски ложью — то же правило, что
        # «полный ответ заменяет все пулы» у Codex. При сбое файл не трогается вовсе.
        try:
            os.remove(limits)
        except FileNotFoundError:
            pass
    write_json(os.path.join(folder, "limits-status.json"),
               {"ts": int(time.time()), "provider": "antigravity", "state": state, "detail": detail},
               mode=SECURE_FILE)
    return f"{state} {detail}".strip()


def command(argv):
    """`mcpbar.py antigravity-limits`. Код 0 при любом исходе опроса: исход лежит в
    limits-status.json, а ненулевой код spawnBackend пишет в лог — отказ по региону попадал бы
    туда каждые 15 минут."""
    print(fetch_antigravity_limits())
    return 0
