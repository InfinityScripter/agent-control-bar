#!/usr/bin/env python3
"""Команда `opencode-limits`: лимиты подписки OpenCode Go → opencode/limits.json.

Наружу отсюда не уходит ни один запрос: вместо `mcpbar.no_redirect_opener` стоит подставной
открыватель, который запоминает запросы и отвечает заданным, а любая попытка открыть настоящее
соединение валит случай. Один класс, OverRealSockets, ходит через настоящий urllib — но только
к своим серверам на 127.0.0.1. Каталог данных OpenCode, домашний каталог и корень состояния —
временные: настоящие ~/.local/share/opencode и ~/.claude/control-bar не читаются и не пишутся.
Ключи в случаях — выдуманные строки.
"""

import calendar
import contextlib
import io
import json
import os
import shutil
import socket
import sqlite3
import ssl
import stat
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.error
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "scripts"))

import mcpbar  # noqa: E402
import mcpbar_opencode  # noqa: E402

NOW = calendar.timegm((2026, 12, 9, 10, 0, 0))
SESSION_RESET = calendar.timegm((2026, 12, 9, 12, 30, 0))
WEEK_RESET = calendar.timegm((2026, 12, 14, 0, 0, 0))
MONTH_RESET = calendar.timegm((2027, 1, 1, 0, 0, 0))

GO_KEY = "fake-go-key-from-auth-json"
CONSOLE_DB_KEY = "fake-console-key-from-database"
GO_DB_KEY = "fake-go-key-from-database"
ALL_KEYS = (GO_KEY, CONSOLE_DB_KEY, GO_DB_KEY)


def window(percent, resets):
    return {"percent": percent, "resetsAt": resets}


def usage(rolling=None, weekly=None, monthly=None, **extra):
    """Ответ эндпоинта в форме, которую читает T3 Code (схема UsageResponse)."""
    body = {"usage": {
        "rolling": rolling or window(12.4, "2026-12-09T12:30:00.000Z"),
        "weekly": weekly or window(40, "2026-12-14T00:00:00.000Z"),
        "monthly": monthly or window(71.5, "2027-01-01T00:00:00.000Z"),
    }}
    body.update(extra)
    return body


SUCCESS = usage()
WINDOWS = [
    {"kind": "session", "name": "Session", "used_percentage": 12, "resets_at": SESSION_RESET,
     "window_minutes": 300},
    {"kind": "weekly", "name": "Weekly", "used_percentage": 40, "resets_at": WEEK_RESET,
     "window_minutes": 10080},
    {"kind": "monthly", "name": "Monthly", "used_percentage": 72, "resets_at": MONTH_RESET},
]


class FakeReply:
    def __init__(self, body, status=200):
        self.body, self.status = body, status

    def read(self, amount=-1):
        return self.body if amount is None or amount < 0 else self.body[:amount]

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


class FakeOpener:
    """Вместо `no_redirect_opener()`: запоминает запросы и отвечает по ключу из Authorization.

    Ответ — dict или bytes (тело с кодом 200), int (код отказа: urllib поднимает на него
    HTTPError) или исключение.
    """

    def __init__(self):
        self.requests, self.timeouts = [], []
        self.answers, self.default = {}, SUCCESS

    def keys_asked(self):
        return [request.get_header("Authorization")[len("Bearer "):] for request in self.requests]

    def open(self, request, timeout=None):
        self.requests.append(request)
        self.timeouts.append(timeout)
        answer = self.answers.get(self.keys_asked()[-1], self.default)
        if isinstance(answer, BaseException):
            raise answer
        if isinstance(answer, int):
            raise urllib.error.HTTPError(request.full_url, answer, "refused", {}, None)
        return FakeReply(answer if isinstance(answer, bytes) else json.dumps(answer).encode())


class OpenCodeCase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.root = os.path.join(self.tmp, "control-bar")
        self.data = os.path.join(self.tmp, "share", "opencode")
        os.makedirs(self.data)
        self.opener = FakeOpener()
        connect = mock.patch.object(socket, "create_connection", side_effect=AssertionError("network in a test"))
        self.connect = connect.start()
        self.addCleanup(lambda: self.assertFalse(self.connect.called, "a test opened a real connection"))
        self.addCleanup(connect.stop)
        for patch in (mock.patch.object(mcpbar, "ROOT", self.root),
                      mock.patch.object(mcpbar, "HOME", os.path.join(self.tmp, "home")),
                      mock.patch("time.time", return_value=NOW),
                      mock.patch.object(mcpbar, "no_redirect_opener", return_value=self.opener),
                      mock.patch.object(mcpbar_opencode, "opencode_data_dir", return_value=self.data)):
            patch.start()
            self.addCleanup(patch.stop)

    @property
    def limits(self):
        return os.path.join(self.root, "opencode", "limits.json")

    @property
    def status_file(self):
        return os.path.join(self.root, "opencode", "limits-status.json")

    @property
    def database_file(self):
        return os.path.join(self.data, "opencode.db")

    def status(self):
        with open(self.status_file) as fh:
            return json.load(fh)

    def outcome(self):
        return self.status()["state"], self.status()["detail"]

    def auth(self, content=None):
        """auth.json OpenCode: по умолчанию — с ключом Go, как его пишет `opencode auth login`."""
        if content is None:
            content = {"opencode-go": {"type": "api", "key": GO_KEY}}
        with open(os.path.join(self.data, "auth.json"), "w") as fh:
            fh.write(content if isinstance(content, str) else json.dumps(content))

    def database(self, rows):
        """opencode.db с таблицей credential; строка — (id, integration_id, value, active, time_created)."""
        with contextlib.closing(sqlite3.connect(self.database_file)) as connection:
            connection.execute("CREATE TABLE credential (id TEXT PRIMARY KEY, integration_id TEXT, "
                               "value TEXT, active INTEGER, time_created INTEGER)")
            connection.executemany("INSERT INTO credential VALUES (?, ?, ?, ?, ?)", [
                (row[0], row[1], row[2] if isinstance(row[2], str) else json.dumps(row[2]), row[3], row[4])
                for row in rows])
            connection.commit()

    def previous_figures(self):
        """Прежние цифры на диске — их сбой обязан оставить байт в байт."""
        mcpbar.write_json(self.limits, {"ts": NOW - 900, "source": "opencode-go", "windows": [
            {"kind": "session", "name": "Session", "used_percentage": 40}]}, mode=0o600)
        return self.figures_bytes()

    def figures_bytes(self):
        with open(self.limits, "rb") as fh:
            return fh.read()

    def written(self):
        """Всё, что лежит под корнем состояния, одним куском — для поиска ключа."""
        found = []
        for folder, _, names in os.walk(self.root):
            for name in names:
                with open(os.path.join(folder, name), "rb") as fh:
                    found.append(name.encode() + b"\n" + fh.read())
        return b"\n".join(found).decode("utf-8", "replace")


class FetchOpenCodeLimits(OpenCodeCase):
    def test_success_writes_three_windows_and_ok_status(self):
        self.auth()
        self.assertEqual(mcpbar_opencode.fetch_opencode_limits(), "ok")
        with open(self.limits) as fh:
            self.assertEqual(json.load(fh), {"ts": NOW, "source": "opencode-go", "windows": WINDOWS})
        self.assertEqual(self.status(), {"ts": NOW, "provider": "opencode", "state": "ok", "detail": ""})
        for path in (self.limits, self.status_file):
            self.assertEqual(stat.S_IMODE(os.stat(path).st_mode), 0o600, path)
        # Оба каталога: makedirs со своим mode закрывает только последний в пути.
        for directory in (self.root, os.path.dirname(self.limits)):
            self.assertEqual(stat.S_IMODE(os.stat(directory).st_mode), 0o700, directory)

    def test_request_goes_only_to_opencode_ai_over_https(self):
        self.auth()
        mcpbar_opencode.fetch_opencode_limits()
        self.assertEqual(len(self.opener.requests), 1)
        request = self.opener.requests[0]
        self.assertEqual(request.full_url, "https://opencode.ai/zen/go/v1/usage")
        self.assertEqual((request.type, request.host), ("https", "opencode.ai"))
        self.assertEqual(request.get_method(), "GET")
        self.assertIsNone(request.data)
        self.assertEqual(request.get_header("Authorization"), "Bearer " + GO_KEY)
        self.assertEqual(self.opener.timeouts, [10])
        # Честное имя: приложение не выдаёт себя за OpenCode.
        agent = request.get_header("User-agent")
        self.assertIn("agent-control-bar", agent)
        self.assertNotIn("opencode", agent.lower())
        # Ключ не уходит ничем, кроме одного заголовка.
        for name, value in request.header_items():
            if name != "Authorization":
                self.assertNotIn(GO_KEY, value, name)
        self.assertNotIn(GO_KEY, request.full_url)

    def test_redirect_is_refused_and_is_a_failed_check(self):
        # Открыватель — общий `no_redirect_opener`: редирект в нём не исполняется, а приходит
        # кодом 3xx. Что он не уносит Authorization на другой хост, проверяет OverRealSockets
        # ниже на настоящих локальных серверах.
        self.auth()
        before = self.previous_figures()
        mcpbar.no_redirect_opener.assert_not_called()
        self.opener.default = 302
        self.assertEqual(mcpbar_opencode.fetch_opencode_limits(), "failed http_error")
        mcpbar.no_redirect_opener.assert_called_once_with()
        self.assertEqual(len(self.opener.requests), 1)
        self.assertEqual(self.figures_bytes(), before)

    def test_keys_are_tried_in_t3_order_until_one_is_accepted(self):
        self.auth()
        self.database([("a", "opencode", {"type": "key", "key": CONSOLE_DB_KEY}, 1, 100),
                       ("b", "opencode-go", {"type": "key", "key": GO_DB_KEY}, 1, 100)])
        self.assertEqual(mcpbar_opencode.stored_keys(self.data), [CONSOLE_DB_KEY, GO_DB_KEY, GO_KEY])

        self.assertEqual(mcpbar_opencode.fetch_opencode_limits(), "ok")
        self.assertEqual(self.opener.keys_asked(), [CONSOLE_DB_KEY])

        for label, answers, asked in (
                ("403 moves on", {CONSOLE_DB_KEY: 403}, [CONSOLE_DB_KEY, GO_DB_KEY]),
                ("401 moves on", {CONSOLE_DB_KEY: 401, GO_DB_KEY: 403}, [CONSOLE_DB_KEY, GO_DB_KEY, GO_KEY])):
            with self.subTest(label):
                self.opener.requests.clear()
                self.opener.answers = answers
                self.assertEqual(mcpbar_opencode.fetch_opencode_limits(), "ok")
                self.assertEqual(self.opener.keys_asked(), asked)

        # Только 401 и 403 значат «попробуй другой ключ»: остальное — ответ сервиса как он есть.
        self.opener.requests.clear()
        self.opener.answers = {CONSOLE_DB_KEY: 500}
        self.assertEqual(mcpbar_opencode.fetch_opencode_limits(), "failed http_error")
        self.assertEqual(self.opener.keys_asked(), [CONSOLE_DB_KEY])

    def test_the_same_key_in_two_places_is_asked_once(self):
        self.auth()
        self.database([("a", "opencode", {"type": "key", "key": GO_KEY}, 1, 100),
                       ("b", "opencode-go", {"type": "key", "key": " " + GO_KEY + "\n"}, 1, 100)])
        self.opener.default = 401
        mcpbar_opencode.fetch_opencode_limits()
        self.assertEqual(self.opener.keys_asked(), [GO_KEY])

    def test_403_is_no_subscription_and_removes_figures(self):
        self.auth()
        self.database([("a", "opencode", {"type": "key", "key": CONSOLE_DB_KEY}, 1, 100)])
        for label, answers in (("every key", {CONSOLE_DB_KEY: 403, GO_KEY: 403}),
                               ("last key", {CONSOLE_DB_KEY: 401, GO_KEY: 403}),
                               # Ключ, который сервис узнал и которому отказал в подписке, весит
                               # больше, чем устаревший ключ рядом с ним.
                               ("first key", {CONSOLE_DB_KEY: 403, GO_KEY: 401})):
            with self.subTest(label):
                self.previous_figures()
                self.opener.answers = answers
                self.assertEqual(mcpbar_opencode.fetch_opencode_limits(), "empty no_subscription")
                self.assertEqual(self.status(), {"ts": NOW, "provider": "opencode",
                                                 "state": "empty", "detail": "no_subscription"})
                # Сервис ответил, что подписки нет: прежние полоски стали бы ложью.
                self.assertFalse(os.path.exists(self.limits))

    def test_401_with_every_key_is_not_signed_in_and_keeps_figures(self):
        self.auth()
        self.database([("a", "opencode", {"type": "key", "key": CONSOLE_DB_KEY}, 1, 100)])
        before = self.previous_figures()
        self.opener.default = 401
        self.assertEqual(mcpbar_opencode.fetch_opencode_limits(), "failed not_signed_in")
        self.assertEqual(self.opener.keys_asked(), [CONSOLE_DB_KEY, GO_KEY])
        self.assertEqual(self.outcome(), ("failed", "not_signed_in"))
        self.assertEqual(self.figures_bytes(), before)

    def test_no_key_asks_nothing(self):
        cases = {
            "empty data dir": None,
            "another provider only": {"anthropic": {"type": "api", "key": "fake-other-provider-key"}},
            # Запись Go другого типа — не ключ API: T3 берёт только {type: "api", key}.
            "oauth entry": {"opencode-go": {"type": "oauth", "access": "fake-access", "refresh": "fake-refresh"}},
            "key is not a string": {"opencode-go": {"type": "api", "key": 42}},
            "blank key": {"opencode-go": {"type": "api", "key": "  \n"}},
            "entry is not an object": {"opencode-go": "fake-go-key-as-a-bare-string"},
            "root is an array": [{"opencode-go": {"type": "api", "key": GO_KEY}}],
            "not JSON": "{\"opencode-go\": ",
        }
        for label, content in cases.items():
            with self.subTest(label):
                self.previous_figures()
                if content is not None:
                    self.auth(content)
                self.assertEqual(mcpbar_opencode.fetch_opencode_limits(), "empty no_key")
                self.assertEqual(self.status(), {"ts": NOW, "provider": "opencode",
                                                 "state": "empty", "detail": "no_key"})
                self.assertEqual(self.opener.requests, [])
                # Ключа больше нет — цифры прежнего ключа никто не обновит.
                self.assertFalse(os.path.exists(self.limits))

    def test_transport_and_http_failures_keep_figures(self):
        self.auth()
        before = self.previous_figures()
        cases = (
            ("timeout", socket.timeout("timed out")),
            ("timeout", TimeoutError("timed out")),
            ("timeout", urllib.error.URLError(socket.timeout("timed out"))),
            ("network", urllib.error.URLError(socket.gaierror(8, "nodename nor servname provided"))),
            ("network", ConnectionResetError(54, "Connection reset by peer")),
            ("network", ssl.SSLError("certificate verify failed")),
            ("network", ValueError("something urllib did not expect")),
            ("http_error", 500),
            ("http_error", 429),
            ("http_error", 404),
            ("http_error", 301),
        )
        for detail, answer in cases:
            with self.subTest(answer=repr(answer)):
                self.opener.default = answer
                self.assertEqual(mcpbar_opencode.fetch_opencode_limits(), "failed " + detail)
                self.assertEqual(self.status(), {"ts": NOW, "provider": "opencode",
                                                 "state": "failed", "detail": detail})
                self.assertEqual(self.figures_bytes(), before)

    def test_unexpected_reply_is_invalid_reply(self):
        self.auth()
        nan = json.dumps(SUCCESS).replace("12.4", "NaN").encode()
        self.assertIn(b"NaN", nan)
        cases = {
            "not JSON": b"<html>Just a moment...</html>",
            "empty body": b"",
            "not UTF-8": b"\xff\xfe{}",
            "array": [SUCCESS],
            "no usage": {"rolling": SUCCESS["usage"]["rolling"]},
            "usage is a list": {"usage": [1, 2, 3]},
            "window missing": {"usage": {k: v for k, v in SUCCESS["usage"].items() if k != "monthly"}},
            "window renamed": {"usage": dict(SUCCESS["usage"], daily=SUCCESS["usage"]["rolling"], rolling=None)},
            "window is a number": usage(weekly=55),
            "percent is a string": usage(rolling=window("12", "2026-12-09T12:30:00Z")),
            "percent is a bool": usage(rolling=window(True, "2026-12-09T12:30:00Z")),
            "percent is null": usage(rolling=window(None, "2026-12-09T12:30:00Z")),
            "percent renamed": usage(rolling={"usedPercent": 12, "resetsAt": "2026-12-09T12:30:00Z"}),
            "percent is NaN": nan,
            "percent is Infinity": json.dumps(SUCCESS).replace("12.4", "Infinity").encode(),
            "percent longer than a float": json.dumps(SUCCESS).replace("12.4", "1" + "0" * 400).encode(),
            "reset missing": usage(monthly={"percent": 5}),
            "reset is a number": usage(monthly=window(5, MONTH_RESET)),
            "oversized": json.dumps(SUCCESS).encode() + b" " * mcpbar_opencode.REPLY_LIMIT,
        }
        before = self.previous_figures()
        for label, body in cases.items():
            with self.subTest(label):
                self.opener.default = body
                self.assertEqual(mcpbar_opencode.fetch_opencode_limits(), "failed invalid_reply")
                self.assertEqual(self.outcome(), ("failed", "invalid_reply"))
                self.assertEqual(self.figures_bytes(), before)

    def test_command_exits_zero_for_every_categorised_outcome(self):
        self.database([("a", "opencode", {"type": "key", "key": CONSOLE_DB_KEY}, 1, 100)])
        outcomes = (
            ("no key", False, SUCCESS, "empty no_key"),
            ("ok", True, SUCCESS, "ok"),
            ("no subscription", True, 403, "empty no_subscription"),
            ("signed out", True, 401, "failed not_signed_in"),
            ("timeout", True, socket.timeout(), "failed timeout"),
            ("network", True, urllib.error.URLError("unreachable"), "failed network"),
            ("unreadable", True, b"nope", "failed invalid_reply"),
            ("server error", True, 503, "failed http_error"),
        )
        seen = set()
        for label, with_keys, answer, line in outcomes:
            with self.subTest(label), contextlib.redirect_stdout(io.StringIO()) as printed:
                self.opener.default = answer
                data = self.data if with_keys else os.path.join(self.tmp, "nowhere")
                mcpbar_opencode.opencode_data_dir.return_value = data
                self.assertEqual(mcpbar.main(["opencode-limits"]), 0)
                self.assertEqual(printed.getvalue().strip(), line)
                self.assertEqual(" ".join(self.outcome()).strip(), line)
                seen.add(self.status()["detail"])
        # Swift подбирает фразу по этим спискам: категория вне них осталась бы без своей фразы.
        self.assertEqual(seen - {""}, set(mcpbar_opencode.FAILED_DETAILS) | set(mcpbar_opencode.EMPTY_DETAILS))

    def test_budget_stays_under_the_app_deadline(self):
        # BackendCommand.deadline у лимитов — 120 с. Ключей не больше трёх, на каждый один запрос.
        self.assertEqual(mcpbar_opencode.USAGE_TIMEOUT, 10)
        self.assertLess(3 * mcpbar_opencode.USAGE_TIMEOUT + 2 * mcpbar_opencode.DB_BUSY_SECONDS + 5, 120)


class KeyStaysInTheHeader(OpenCodeCase):
    """Ключ живёт в памяти процесса и в одном заголовке одного запроса — больше нигде."""

    def setUp(self):
        super().setUp()
        self.auth()
        self.database([("a", "opencode", {"type": "key", "key": CONSOLE_DB_KEY}, 1, 100),
                       ("b", "opencode-go", {"type": "key", "key": GO_DB_KEY}, 1, 100)])

    def run_command(self):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = mcpbar.main(["opencode-limits"])
        return code, out.getvalue() + err.getvalue()

    def assert_no_key(self, text, where):
        for key in ALL_KEYS:
            self.assertNotIn(key, text, where)

    def test_key_never_reaches_files_or_output(self):
        echo = dict(SUCCESS, key=GO_KEY, account={"token": CONSOLE_DB_KEY})
        echo["usage"] = dict(SUCCESS["usage"], rolling=dict(SUCCESS["usage"]["rolling"], apiKey=GO_DB_KEY))
        leaky = "Bearer %s was rejected" % CONSOLE_DB_KEY
        answers = (
            ("reply echoes the keys", echo, "ok"),
            ("unreadable reply holding a key", ("denied for " + GO_KEY).encode(), "failed invalid_reply"),
            ("refusals", 401, "failed not_signed_in"),
            # Так http.client отказывает в заголовке: значение целиком стоит в тексте исключения.
            ("exception quoting the header", ValueError("Invalid header value b'%s'" % leaky), "failed network"),
            ("URLError quoting the header", urllib.error.URLError(leaky), "failed network"),
            ("HTTPError quoting the header", urllib.error.HTTPError(
                "https://opencode.ai/zen/go/v1/usage", 500, leaky, {"X-Echo": leaky}, None), "failed http_error"),
        )
        for label, answer, line in answers:
            with self.subTest(label):
                self.opener.default = answer
                code, printed = self.run_command()
                self.assertEqual((code, printed.strip()), (0, line))
                self.assert_no_key(printed, "stdout and stderr")
                self.assert_no_key(self.written(), "state files")
                self.assertEqual(sorted(os.listdir(os.path.dirname(self.status_file))),
                                 ["limits-status.json", "limits.json"])

    def test_no_exception_carries_the_key(self):
        # Что бы ни сломалось по дороге, наружу не выходит исключение — а значит, и его текст.
        for answer in (ValueError("Invalid header value b'Bearer %s'" % CONSOLE_DB_KEY),
                       RuntimeError(GO_KEY), OSError(5, GO_DB_KEY)):
            with self.subTest(type(answer).__name__):
                self.opener.default = answer
                record, state, detail = mcpbar_opencode.opencode_outcome(self.data, NOW)
                self.assertEqual((record, state, detail), (None, "failed", "network"))

    def test_key_that_cannot_be_a_header_is_never_sent(self):
        # urllib на таком значении поднимает ValueError с самим значением в тексте. Сюда доходить
        # нельзя: строка с переводом строки или пробелом — не ключ.
        for label, key in (("line break", "fake-key\r\nX-Injected: 1"), ("space inside", "fake key"),
                           ("not ASCII", "fake-ключ"), ("control character", "fake\x00key"),
                           ("absurdly long", "k" * 5000)):
            with self.subTest(label):
                self.auth({"opencode-go": {"type": "api", "key": key}})
                self.assertEqual(mcpbar_opencode.stored_keys(self.data), [CONSOLE_DB_KEY, GO_DB_KEY])
        os.remove(self.database_file)
        self.auth({"opencode-go": {"type": "api", "key": "fake-key\nX-Injected: 1"}})
        code, printed = self.run_command()
        self.assertEqual((code, printed.strip()), (0, "empty no_key"))
        self.assertEqual(self.opener.requests, [])

    def test_no_process_is_started(self):
        # Ключ не может оказаться в аргументах процесса, которого нет: модуль ничего не запускает.
        self.assertNotIn("subprocess", vars(mcpbar_opencode))
        with mock.patch.object(subprocess, "Popen") as popen, mock.patch.object(os, "system") as system, \
                mock.patch.object(os, "posix_spawn") as spawn:
            for answer in (SUCCESS, 403, socket.timeout()):
                self.opener.default = answer
                self.run_command()
        for started in (popen, system, spawn):
            started.assert_not_called()
        self.assert_no_key(" ".join(sys.argv), "this process's arguments")


class OverRealSockets(unittest.TestCase):
    """Тот же опрос через настоящий urllib и настоящий `no_redirect_opener`, но против серверов
    на 127.0.0.1: подставной открыватель не знает, чем на деле отвечает urllib на 403, редирект
    и молчащий сервер. Наружу не уходит ни один запрос — адрес эндпоинта подменён локальным."""

    def setUp(self):
        import http.server
        import threading

        self.seen = {"front": [], "target": []}
        self.mode = "ok"
        self.release = threading.Event()
        case = self

        class Quiet(http.server.BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def answer(self, code, body=b"", location=None):
                self.send_response(code)
                if location:
                    self.send_header("Location", location)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        class Target(Quiet):
            def do_GET(self):
                case.seen["target"].append(self.headers.get("Authorization"))
                self.answer(200, json.dumps(SUCCESS).encode())

        class Front(Quiet):
            def do_GET(self):
                case.seen["front"].append((self.path, self.headers.get("Authorization"),
                                           self.headers.get("User-Agent")))
                if case.mode == "ok":
                    self.answer(200, json.dumps(SUCCESS).encode())
                elif case.mode == "redirect":
                    self.answer(302, location=case.target_url)
                elif case.mode == "silent":
                    case.release.wait(10)
                else:
                    self.answer(int(case.mode), b"refused")

        self.servers = [http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler) for handler in (Front, Target)]
        for server in self.servers:
            server.daemon_threads = True
            threading.Thread(target=server.serve_forever, daemon=True).start()
        front, target = ("http://127.0.0.1:%d/zen/go/v1/usage" % server.server_address[1] for server in self.servers)
        self.target_url = target

        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.root = os.path.join(self.tmp, "control-bar")
        data = os.path.join(self.tmp, "share", "opencode")
        os.makedirs(data)
        with open(os.path.join(data, "auth.json"), "w") as fh:
            json.dump({"opencode-go": {"type": "api", "key": GO_KEY}}, fh)
        for patch in (mock.patch.object(mcpbar, "ROOT", self.root),
                      mock.patch("time.time", return_value=NOW),
                      mock.patch.object(mcpbar_opencode, "USAGE_URL", front),
                      mock.patch.object(mcpbar_opencode, "opencode_data_dir", return_value=data)):
            patch.start()
            self.addCleanup(patch.stop)

    def tearDown(self):
        self.release.set()
        for server in self.servers:
            server.shutdown()
            server.server_close()

    def test_real_answers_map_to_the_same_outcomes(self):
        self.assertEqual(mcpbar_opencode.fetch_opencode_limits(), "ok")
        self.assertEqual(self.seen["front"], [("/zen/go/v1/usage", "Bearer " + GO_KEY, mcpbar_opencode.USER_AGENT)])
        with open(os.path.join(self.root, "opencode", "limits.json")) as fh:
            self.assertEqual(json.load(fh)["windows"], WINDOWS)
        for mode, line in (("401", "failed not_signed_in"), ("500", "failed http_error"),
                           ("403", "empty no_subscription")):
            with self.subTest(mode):
                self.mode = mode
                self.assertEqual(mcpbar_opencode.fetch_opencode_limits(), line)

    def test_redirect_does_not_carry_the_key_to_another_host(self):
        self.mode = "redirect"
        self.assertEqual(mcpbar_opencode.fetch_opencode_limits(), "failed http_error")
        self.assertEqual(len(self.seen["front"]), 1)
        self.assertEqual(self.seen["target"], [], "Authorization уехал по редиректу")

    def test_silent_server_is_a_timeout_and_a_closed_port_is_network(self):
        self.mode = "silent"
        with mock.patch.object(mcpbar_opencode, "USAGE_TIMEOUT", 0.3):
            self.assertEqual(mcpbar_opencode.fetch_opencode_limits(), "failed timeout")
        self.release.set()
        with contextlib.closing(socket.socket()) as unused:
            unused.bind(("127.0.0.1", 0))
            closed = "http://127.0.0.1:%d/zen/go/v1/usage" % unused.getsockname()[1]
        with mock.patch.object(mcpbar_opencode, "USAGE_URL", closed):
            self.assertEqual(mcpbar_opencode.fetch_opencode_limits(), "failed network")


class StoredKeys(OpenCodeCase):
    """Где OpenCode держит ключ и какие записи считаются — по usageLimits.ts из T3 Code."""

    def keys(self):
        return mcpbar_opencode.stored_keys(self.data)

    def test_newest_active_credential_of_each_integration_counts(self):
        self.database([
            ("a", "opencode", {"type": "key", "key": "fake-older-console-key"}, 1, 100),
            ("b", "opencode", {"type": "key", "key": CONSOLE_DB_KEY}, 1, 200),
            ("c", "opencode", {"type": "key", "key": "fake-switched-off-key"}, 0, 300),
            # active NULL — не «выключен» (`active IS NOT 0`), но после явно включённых.
            ("d", "opencode-go", {"type": "key", "key": "fake-unflagged-go-key"}, None, 900),
            ("e", "opencode-go", {"type": "key", "key": GO_DB_KEY, "metadata": None}, 1, 100),
            ("f", "anthropic", {"type": "key", "key": "fake-other-provider-key"}, 1, 999),
        ])
        self.assertEqual(self.keys(), [CONSOLE_DB_KEY, GO_DB_KEY])
        # Выключенная запись не ключ, даже когда другой нет; запись без флага — ключ.
        os.remove(self.database_file)
        self.database([("c", "opencode", {"type": "key", "key": "fake-switched-off-key"}, 0, 300),
                       ("d", "opencode-go", {"type": "key", "key": "fake-unflagged-go-key"}, None, 900)])
        self.assertEqual(self.keys(), ["fake-unflagged-go-key"])

    def test_key_of_another_server_is_not_sent_to_opencode_ai(self):
        accepted = ("https://opencode.ai/console", "https://opencode.ai/console/",
                    "https://OpenCode.ai:443/console//", None)
        refused = ("https://example.com/console", "http://opencode.ai/console", "https://opencode.ai/",
                   "https://opencode.ai/console/team", "https://opencode.ai.example.com/console",
                   "https://opencode.ai:8443/console", "https://opencode.ai:port/console", "not a url", "",
                   # T3 пропускает сервер, который не строка; здесь это тоже «чужой сервер».
                   42, ["https://opencode.ai/console"])
        for servers, expected in ((accepted, [GO_DB_KEY]), (refused, [])):
            for server in servers:
                with self.subTest(server=server):
                    if os.path.exists(self.database_file):
                        os.remove(self.database_file)
                    self.database([("a", "opencode-go", {"type": "key", "key": GO_DB_KEY,
                                                         "metadata": {"server": server}}, 1, 100)])
                    self.assertEqual(self.keys(), expected)

    def test_credential_of_another_shape_is_no_key(self):
        values = ("not JSON", json.dumps([GO_DB_KEY]), {"type": "oauth", "key": GO_DB_KEY},
                  {"type": "key", "key": 7}, {"type": "key", "key": "  "},
                  {"type": "key", "key": GO_DB_KEY, "metadata": "https://opencode.ai/console"}, 12)
        for value in values:
            with self.subTest(value=value):
                if os.path.exists(self.database_file):
                    os.remove(self.database_file)
                self.database([("a", "opencode-go", value, 1, 100)])
                self.assertEqual(self.keys(), [])

    def test_database_without_the_table_or_that_is_no_database_is_no_key(self):
        self.auth()
        with contextlib.closing(sqlite3.connect(self.database_file)) as connection:
            connection.execute("CREATE TABLE session (id TEXT)")
            connection.commit()
        self.assertEqual(self.keys(), [GO_KEY])
        with open(self.database_file, "wb") as fh:
            fh.write(b"this is not sqlite" * 100)
        self.assertEqual(self.keys(), [GO_KEY])
        os.remove(self.database_file)
        os.mkdir(self.database_file)
        self.assertEqual(self.keys(), [GO_KEY])

    def test_database_is_opened_read_only_and_left_untouched(self):
        self.database([("a", "opencode", {"type": "key", "key": CONSOLE_DB_KEY}, 1, 100)])
        os.chmod(self.database_file, 0o600)

        def snapshot():
            with open(self.database_file, "rb") as fh:
                return fh.read(), os.stat(self.database_file).st_mtime_ns, sorted(os.listdir(self.data))

        before = snapshot()
        with mock.patch.object(sqlite3, "connect", wraps=sqlite3.connect) as connect:
            self.assertEqual(self.keys(), [CONSOLE_DB_KEY])
        self.assertEqual(snapshot(), before)
        # Одно соединение на обе записи (`opencode` и `opencode-go`), и только через read-only URI.
        self.assertEqual(connect.call_count, 1)
        for call in connect.call_args_list:
            self.assertTrue(call.args[0].startswith("file:"), call.args[0])
            self.assertTrue(call.args[0].endswith("?mode=ro"), call.args[0])
            self.assertIs(call.kwargs["uri"], True)
            self.assertLessEqual(call.kwargs["timeout"], 0.5)
        # Соединение read-only на деле, а не только по тексту URI.
        uri = connect.call_args_list[0].args[0]
        with contextlib.closing(sqlite3.connect(uri, uri=True)) as connection:
            with self.assertRaises(sqlite3.OperationalError):
                connection.execute("DELETE FROM credential")
        # Отсутствующую базу read-only открытие не создаёт.
        os.remove(self.database_file)
        self.assertEqual(self.keys(), [])
        self.assertEqual(os.listdir(self.data), [])

    def test_path_with_uri_characters_still_opens_that_file(self):
        self.data = os.path.join(self.tmp, "odd ?#%20 share", "opencode")
        os.makedirs(self.data)
        self.database([("a", "opencode-go", {"type": "key", "key": GO_DB_KEY}, 1, 100)])
        self.assertEqual(self.keys(), [GO_DB_KEY])

    def test_locked_database_is_skipped_quickly(self):
        self.auth()
        self.database([("a", "opencode", {"type": "key", "key": CONSOLE_DB_KEY}, 1, 100)])
        with contextlib.closing(sqlite3.connect(self.database_file, isolation_level=None)) as writer:
            # OpenCode посреди записи: читатель не ждёт его дольше своего короткого таймаута.
            writer.execute("BEGIN EXCLUSIVE")
            started = time.monotonic()
            self.assertEqual(self.keys(), [GO_KEY])
            self.assertLess(time.monotonic() - started, 2)
            writer.execute("ROLLBACK")
        self.assertEqual(self.keys(), [CONSOLE_DB_KEY, GO_KEY])

    def test_oversized_auth_file_is_not_read_as_a_key(self):
        self.auth(json.dumps({"opencode-go": {"type": "api", "key": GO_KEY}})
                  + " " * mcpbar_opencode.AUTH_LIMIT)
        self.assertEqual(self.keys(), [])


class DataDir(unittest.TestCase):
    def test_xdg_data_home_is_honoured_when_absolute(self):
        with mock.patch.object(mcpbar, "HOME", "/Users/someone"):
            for environ, expected in (
                    ({}, "/Users/someone/.local/share/opencode"),
                    ({"XDG_DATA_HOME": "/Volumes/data/share"}, "/Volumes/data/share/opencode"),
                    ({"XDG_DATA_HOME": ""}, "/Users/someone/.local/share/opencode"),
                    # Относительный путь по спецификации XDG недействителен: от него зависело бы,
                    # из какого каталога приложение запустило скрипт.
                    ({"XDG_DATA_HOME": "share"}, "/Users/someone/.local/share/opencode"),
                    # Ключ читается только из файлов OpenCode, не из окружения.
                    ({"OPENCODE_DATA_DIR": "/elsewhere", "OPENCODE_DB": "other.db"},
                     "/Users/someone/.local/share/opencode")):
                with self.subTest(environ=environ):
                    self.assertEqual(mcpbar_opencode.opencode_data_dir(environ), expected)


class EnvironmentIsNotAKeySource(OpenCodeCase):
    def test_keys_in_the_environment_are_ignored(self):
        environ = {"OPENCODE_API_KEY": "fake-key-from-env",
                   "OPENCODE_AUTH_CONTENT": json.dumps({"opencode-go": {"type": "api", "key": "fake-key-from-env"}})}
        with mock.patch.dict(os.environ, environ):
            self.assertEqual(mcpbar_opencode.fetch_opencode_limits(), "empty no_key")
        self.assertEqual(self.opener.requests, [])


class OpenCodeRecord(unittest.TestCase):
    def record(self, body):
        return mcpbar_opencode.opencode_limits_record(json.dumps(body).encode(), NOW)

    def windows(self, **windows):
        record, state, detail = self.record(usage(**windows))
        self.assertEqual((state, detail), ("ok", ""))
        return {found["kind"]: found for found in record["windows"]}

    def test_percent_is_rounded_and_clamped(self):
        for percent, expected in ((0, 0), (0.4, 0), (0.5, 1), (12.4, 12), (99.5, 100), (100, 100),
                                  (250, 100), (-3, 0), (1e300, 100), (-1e300, 0)):
            with self.subTest(percent=percent):
                found = self.windows(rolling=window(percent, "2026-12-09T12:30:00Z"))["session"]
                self.assertEqual(found["used_percentage"], expected)
                self.assertIs(type(found["used_percentage"]), int)

    def test_reset_is_kept_only_when_sane(self):
        five_hours = NOW + 300 * 60
        cases = (
            ("2026-12-09T12:30:00.000Z", SESSION_RESET),
            ("2026-12-09T14:30:00+02:00", SESSION_RESET),
            ("2026-12-09T15:00:00Z", five_hours),
            # Сброс дальше, чем длится само окно, не может быть правдой: темп по нему был бы ложным.
            ("2026-12-09T18:00:00Z", None),
            ("2026-12-09T09:59:59Z", None),      # уже прошёл
            ("2026-12-09T12:30:00", None),       # без зоны
            ("2026-12-09", None),
            ("2026-02-30T12:30:00Z", None),
            ("soon", None),
            ("", None),
        )
        for text, expected in cases:
            with self.subTest(text=text):
                found = self.windows(rolling=window(10, text))["session"]
                self.assertEqual(found.get("resets_at"), expected)
                self.assertEqual("resets_at" in found, expected is not None)
        # У месячного окна длительности нет — и верхней границы для сброса тоже.
        monthly = self.windows(monthly=window(10, "2027-01-08T00:00:00Z"))["monthly"]
        self.assertEqual(monthly, {"kind": "monthly", "name": "Monthly", "used_percentage": 10,
                                   "resets_at": calendar.timegm((2027, 1, 8, 0, 0, 0))})

    def test_extra_fields_are_ignored_not_copied(self):
        record, state, _ = self.record(usage(plan="go", email="someone@example.com",
                                             rolling=dict(window(10, "2026-12-09T12:30:00Z"), note="x")))
        self.assertEqual(state, "ok")
        self.assertEqual(sorted(record), ["source", "ts", "windows"])
        self.assertEqual([sorted(found) for found in record["windows"]], [
            ["kind", "name", "resets_at", "used_percentage", "window_minutes"],
            ["kind", "name", "resets_at", "used_percentage", "window_minutes"],
            ["kind", "name", "resets_at", "used_percentage"]])


if __name__ == "__main__":
    unittest.main(verbosity=2)
