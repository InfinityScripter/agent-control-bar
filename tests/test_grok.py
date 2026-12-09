#!/usr/bin/env python3
"""Команда `grok-limits`: лимит плана Grok из `grok usage --json` → grok/limits.json.

Настоящий grok здесь не запускается никогда: каждый случай подставляет свой исполняемый файл
(`#!/usr/bin/python3` во временном каталоге), а `find_grok` без подстановки возвращает "".
Корень состояния тоже временный — настоящие ~/.claude/control-bar/grok и ~/.grok не трогаются.
"""

import calendar
import contextlib
import io
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(REPO, "scripts"))

import mcpbar  # noqa: E402
import mcpbar_antigravity  # noqa: E402
import mcpbar_grok  # noqa: E402

NOW = calendar.timegm((2026, 12, 9, 10, 0, 0))
RESETS = calendar.timegm((2026, 12, 17, 13, 10, 31))
DAY = 24 * 60 * 60
# Ответ grok дословно, как его сняли вживую 09.12.2026 (план Team, лимит исчерпан).
LIVE = {"status": "ok", "plan": "Team", "period": "monthly", "usedPercent": 100.0,
        "resetsAt": "2026-12-17T13:10:31Z", "payAsYouGo": {"mode": "disabled"}, "partialFailure": None}
# Слова отказов из строк и встроенной справки бинаря grok; вживую их никто не видел.
NOT_SIGNED_IN = "Not signed in. Run `grok login` to authenticate.\n"
SHELL_ROUTE = "Error: `grok usage` can't show your plan's usage here yet. Run /usage inside grok instead.\n"


def reply(**changes):
    """Живой ответ с заменёнными полями; значение `...` убирает ключ."""
    found = dict(LIVE)
    found.update(changes)
    return {key: value for key, value in found.items() if value is not ...}


def iso(seconds):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(seconds))


class GrokCase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.root = os.path.join(self.tmp, "control-bar")
        for patch in (mock.patch.object(mcpbar, "ROOT", self.root),
                      mock.patch("time.time", return_value=NOW),
                      # Без своей подстановки случай видит «grok нет», а не настоящий grok.
                      mock.patch.object(mcpbar_grok, "find_grok", return_value="")):
            patch.start()
            self.addCleanup(patch.stop)
        self.seen_file = os.path.join(self.tmp, "seen.json")

    @property
    def limits(self):
        return os.path.join(self.root, "grok", "limits.json")

    @property
    def status_file(self):
        return os.path.join(self.root, "grok", "limits-status.json")

    def status(self):
        with open(self.status_file) as fh:
            return json.load(fh)

    def outcome(self):
        return self.status()["state"], self.status()["detail"]

    def figures(self):
        with open(self.limits) as fh:
            return json.load(fh)

    def grok(self, stdout=b"", stderr=b"", code=0, body=None):
        """Подставной grok: записывает argv и свой stdin, печатает заданное с заданным кодом."""
        if isinstance(stdout, dict):
            stdout = json.dumps(stdout)
        if isinstance(stdout, str):
            stdout = stdout.encode()
        if isinstance(stderr, str):
            stderr = stderr.encode()
        binary = os.path.join(self.tmp, "grok")
        if body is None:
            body = (f"with open({self.seen_file!r}, 'w') as fh:\n"
                    "    json.dump({'argv': sys.argv[1:], 'stdin_is_devnull':\n"
                    "               os.fstat(0).st_rdev == os.stat(os.devnull).st_rdev}, fh)\n"
                    f"sys.stdout.buffer.write({stdout!r})\n"
                    "sys.stdout.flush()\n"
                    f"sys.stderr.buffer.write({stderr!r})\n"
                    "sys.stderr.flush()\n"
                    f"sys.exit({code})\n")
        with open(binary, "w") as fh:
            fh.write("#!/usr/bin/python3\nimport json, os, sys, time\n" + body)
        os.chmod(binary, 0o700)
        mcpbar_grok.find_grok.return_value = binary
        return binary

    def previous_figures(self):
        """Прежние цифры на диске — их сбой обязан оставить байт в байт."""
        mcpbar.write_json(self.limits, {"ts": NOW - 900, "source": "grok-usage", "windows": [
            {"kind": "monthly", "name": "Monthly", "used_percentage": 40}]}, mode=0o600)
        return self.figures_bytes()

    def figures_bytes(self):
        with open(self.limits, "rb") as fh:
            return fh.read()


class FetchGrokLimits(GrokCase):
    def test_live_reply_writes_one_window_and_ok_status(self):
        self.grok(LIVE)
        self.assertEqual(mcpbar_grok.fetch_grok_limits(), "ok")
        with open(self.seen_file) as fh:
            # Без stdin: grok, который решил бы что-то спросить, получает конец ввода, а не ждёт.
            self.assertEqual(json.load(fh), {"argv": ["usage", "--json"], "stdin_is_devnull": True})
        self.assertEqual(self.figures(), {"ts": NOW, "source": "grok-usage", "plan": "Team", "windows": [
            {"kind": "monthly", "name": "Monthly", "used_percentage": 100, "resets_at": RESETS}]})
        self.assertEqual(self.status(), {"ts": NOW, "provider": "grok", "state": "ok", "detail": ""})
        for path in (self.limits, self.status_file):
            self.assertEqual(stat.S_IMODE(os.stat(path).st_mode), 0o600, path)
        # Оба каталога: makedirs со своим mode закрывает только последний в пути.
        for directory in (self.root, os.path.dirname(self.limits)):
            self.assertEqual(stat.S_IMODE(os.stat(directory).st_mode), 0o700, directory)
        # Артефакт для swift-стороны шва: model-проверка разбирает ровно эти файлы.
        os.makedirs(os.path.join(REPO, "build", "seam"), exist_ok=True)
        shutil.copyfile(self.limits, os.path.join(REPO, "build", "seam", "grok-limits.json"))
        shutil.copyfile(self.status_file, os.path.join(REPO, "build", "seam", "grok-limits-status.json"))

    def test_no_plan_limit_statuses_remove_the_figures(self):
        produced = set()
        for word, detail in (("managedByTeam", "managed_by_team"), ("apiKey", "api_key"),
                             ("modelEndpoint", "model_endpoint"), ("selfMetered", "self_metered")):
            with self.subTest(word):
                self.previous_figures()
                self.grok({"status": word})
                self.assertEqual(mcpbar_grok.fetch_grok_limits(), "empty " + detail)
                self.assertEqual(self.outcome(), ("empty", detail))
                # Полный ответ «у этого входа лимита плана нет» делает старую полоску ложью.
                self.assertFalse(os.path.exists(self.limits))
                produced.add(detail)
        # Swift подбирает фразу по каждой категории: новая без строки в EMPTY_DETAILS разошлась бы
        # с ним молча.
        self.assertEqual(produced, set(mcpbar_grok.EMPTY_DETAILS))

    def test_no_billing_data_keeps_the_figures(self):
        # «Данных нет» — не «лимита нет»: прежние цифры остаются со своим возрастом.
        before = self.previous_figures()
        self.grok({"status": "noBillingData"})
        self.assertEqual(mcpbar_grok.fetch_grok_limits(), "failed no_billing_data")
        self.assertEqual(self.figures_bytes(), before)

    def test_partial_reply_is_not_written(self):
        # Ответ, который сам говорит, что часть не загрузилась, за свой процент не ручается:
        # 0 % вместо настоящих 100 % хуже, чем прежняя цифра со своим возрастом.
        before = self.previous_figures()
        for label, partial in (("text", "billing"), ("object", {"payAsYouGo": "timeout"}), ("true", True)):
            with self.subTest(label):
                self.grok(reply(partialFailure=partial, usedPercent=0.0))
                self.assertEqual(mcpbar_grok.fetch_grok_limits(), "failed partial")
                self.assertEqual(self.outcome(), ("failed", "partial"))
                self.assertEqual(self.figures_bytes(), before)
        for label, whole in (("false", False), ("absent", ...)):
            with self.subTest(label):
                self.grok(reply(partialFailure=whole))
                self.assertEqual(mcpbar_grok.fetch_grok_limits(), "ok")

    def test_unreadable_success_is_invalid_reply(self):
        cases = {
            "not JSON": "Usage: plenty",
            "empty stdout": "",
            "a list": json.dumps([LIVE]),
            "no status": reply(status=...),
            "unknown status": reply(status="error"),
            "status not a string": reply(status={"ok": True}),
            "no percent": reply(usedPercent=...),
            "null percent": reply(usedPercent=None),
            "percent as a string": reply(usedPercent="100"),
            "percent as a bool": reply(usedPercent=True),
            "NaN percent": '{"status": "ok", "period": "monthly", "usedPercent": NaN}',
            "no period": reply(period=...),
            "period as a number": reply(period=30),
            "period with a space": reply(period="per month"),
            "empty period": reply(period=""),
            "period too long": reply(period="m" * 33),
            # В JSON-файле имя периода становится ключом плитки: e-mail туда попасть не должен.
            "period with an at sign": reply(period="a@b"),
        }
        before = self.previous_figures()
        for label, stdout in cases.items():
            with self.subTest(label):
                self.grok(stdout)
                self.assertEqual(mcpbar_grok.fetch_grok_limits(), "failed invalid_reply")
                self.assertEqual(self.outcome(), ("failed", "invalid_reply"))
                self.assertEqual(self.figures_bytes(), before)

    def test_oversized_stdout_is_invalid_reply(self):
        answer = json.dumps(LIVE)
        self.grok(answer + " " * (mcpbar_antigravity.AGY_STDOUT_LIMIT - len(answer) + 1))
        self.assertEqual(mcpbar_grok.fetch_grok_limits(), "failed invalid_reply")

    def test_warning_line_before_json_is_tolerated(self):
        self.grok("update available\n" + json.dumps(LIVE) + "\n")
        self.assertEqual(mcpbar_grok.fetch_grok_limits(), "ok")
        self.assertEqual(self.figures()["windows"][0]["used_percentage"], 100)

    def test_failure_texts_map_to_categories(self):
        table = [
            ("not_signed_in", NOT_SIGNED_IN),
            ("not_signed_in", "You are not signed in"),
            ("not_signed_in", "Authentication required. Run `grok login` to re-authenticate."),
            ("not_signed_in", "your login has expired; sign in again with /login"),
            ("unsupported", SHELL_ROUTE),
            ("unsupported", "Grok's background service can't report usage yet"),
            ("unsupported", "Grok’s background service can’t report usage yet"),
            ("timeout", "timed out reading usage"),
            ("service_unavailable", "couldn't reach Grok's background service: connection refused"),
            ("service_unavailable", "Grok quit before it reached its background service"),
            ("service_unavailable", "the background service exited during startup"),
            ("cli_error", "Couldn't load usage"),
            ("cli_error", "segfault"),
            ("cli_error", ""),
        ]
        for expected, text in table:
            with self.subTest(text=text):
                self.assertEqual(mcpbar_grok.classify_grok_failure(text), expected)
        # «can't report usage yet» называет и фоновую службу: проверка порядка, а не подстроки.
        phrased = {category for category, _ in mcpbar_grok.FAILURE_PHRASES}
        self.assertEqual(phrased | {"cli_error", "invalid_reply", "not_installed", "no_billing_data", "partial"},
                         set(mcpbar_grok.FAILED_DETAILS))

    def test_refusal_keeps_figures_and_stores_only_the_category(self):
        before = self.previous_figures()
        for stderr, detail in ((NOT_SIGNED_IN, "not_signed_in"), (SHELL_ROUTE, "unsupported"),
                               ("couldn't reach Grok's background service: no socket\n", "service_unavailable"),
                               ("panic\n", "cli_error")):
            with self.subTest(detail):
                # Ответ в stdout при ненулевом коде не читается: исход назвал сам grok.
                self.grok(stdout=LIVE, stderr=stderr, code=1)
                self.assertEqual(mcpbar_grok.fetch_grok_limits(), "failed " + detail)
                self.assertEqual(self.status(), {"ts": NOW, "provider": "grok", "state": "failed", "detail": detail})
                self.assertEqual(self.figures_bytes(), before)
        with open(self.status_file) as fh:
            self.assertNotIn("socket", fh.read())

    def test_missing_grok_never_runs_anything(self):
        before = self.previous_figures()
        with mock.patch.object(subprocess, "Popen") as popen:
            self.assertEqual(mcpbar_grok.fetch_grok_limits(), "failed not_installed")
        popen.assert_not_called()
        self.assertEqual(self.outcome(), ("failed", "not_installed"))
        self.assertEqual(self.figures_bytes(), before)

    def test_launch_error_is_cli_error(self):
        mcpbar_grok.find_grok.return_value = os.path.join(self.tmp, "gone")
        self.assertEqual(mcpbar_grok.fetch_grok_limits(), "failed cli_error")

    def test_hung_grok_is_stopped_within_its_budget(self):
        pids = os.path.join(self.tmp, "pids")
        self.grok(body=f'''
with open({pids!r}, "w") as fh:
    fh.write("%d %d" % (os.getpid(), os.getpgrp()))
time.sleep(30)
''')
        before = self.previous_figures()
        started = time.monotonic()
        try:
            # 2 с, а не меньше: подставной grok — холодный запуск /usr/bin/python3, на загруженной
            # машине он не успевал бы записать pids до остановки.
            with mock.patch.object(mcpbar_grok, "GROK_TIMEOUT", 2):
                result = mcpbar_grok.fetch_grok_limits()
            self.assertLess(time.monotonic() - started, 5)
            self.assertEqual(result, "failed timeout")
            self.assertEqual(self.outcome(), ("failed", "timeout"))
            self.assertEqual(self.figures_bytes(), before)
            with open(pids) as fh:
                leader, group = (int(part) for part in fh.read().split())
            # Своя группа: остановка по таймауту достаёт и фоновую службу, которую grok успел бы
            # запустить, и не задевает группу самого mcpbar.py.
            self.assertEqual(group, leader)
            with self.assertRaises(ProcessLookupError):
                os.kill(leader, 0)
        finally:
            if os.path.exists(pids):
                with open(pids) as fh:
                    try:
                        os.kill(int(fh.read().split()[0]), 9)
                    except (ProcessLookupError, ValueError, IndexError):
                        pass

    def test_nothing_but_figures_and_categories_reaches_disk(self):
        email = "someone@example.com"
        self.grok(reply(plan="Team of " + email, email=email, account={"id": "acct-secret-1"}),
                  stderr="signed in as " + email)
        self.assertEqual(mcpbar_grok.fetch_grok_limits(), "ok")
        # Только перечисленные поля: чужие ключи ответа в файл не копируются.
        self.assertEqual(self.figures(), {"ts": NOW, "source": "grok-usage", "windows": [
            {"kind": "monthly", "name": "Monthly", "used_percentage": 100, "resets_at": RESETS}]})
        self.grok(stdout=reply(plan=email), stderr=email + " is not signed in", code=1)
        self.assertEqual(mcpbar_grok.fetch_grok_limits(), "failed not_signed_in")
        written = os.listdir(os.path.dirname(self.limits))
        self.assertEqual(sorted(written), ["limits-status.json", "limits.json"])
        for name in written:
            with open(os.path.join(os.path.dirname(self.limits), name)) as fh:
                text = fh.read()
            self.assertNotIn("@", text, name)
            self.assertNotIn("acct-secret-1", text, name)

    def test_command_exits_zero_for_every_categorised_outcome(self):
        outcomes = (
            ("ok", dict(stdout=LIVE), ""),
            ("empty", dict(stdout={"status": "apiKey"}), "api_key"),
            ("unreadable", dict(stdout="nope"), "invalid_reply"),
            ("refusal", dict(stderr=NOT_SIGNED_IN, code=1), "not_signed_in"),
            ("crash", dict(stderr="segfault", code=139), "cli_error"),
        )
        for label, run, detail in outcomes:
            with self.subTest(label), contextlib.redirect_stdout(io.StringIO()):
                self.grok(**run)
                self.assertEqual(mcpbar.main(["grok-limits"]), 0)
                self.assertEqual(self.status()["detail"], detail)
        mcpbar_grok.find_grok.return_value = ""
        with contextlib.redirect_stdout(io.StringIO()) as printed:
            self.assertEqual(mcpbar.main(["grok-limits"]), 0)
        self.assertEqual(printed.getvalue().strip(), "failed not_installed")


class GrokRecord(unittest.TestCase):
    """Разбор ответа без запуска: период, процент, срок сброса, имя плана."""

    def window(self, **changes):
        record, state, detail = mcpbar_grok.grok_limits_record(reply(**changes), NOW)
        self.assertEqual((state, detail), ("ok", ""))
        self.assertEqual(len(record["windows"]), 1)
        return record["windows"][0]

    def test_period_names_the_window(self):
        # Срок живого месячного ответа — через 8 с лишним дней, для недели такого не бывает.
        self.assertEqual(self.window(period="weekly", resetsAt=iso(NOW + 5 * DAY)), {
            "kind": "weekly", "name": "Weekly", "used_percentage": 100, "resets_at": NOW + 5 * DAY,
            "window_minutes": 7 * 24 * 60})
        # В месяце от 28 до 31 дня, а ответ не говорит, сколько в этом: длительности нет вовсе.
        self.assertNotIn("window_minutes", self.window(period="monthly"))
        # Незнакомый период остаётся своим словом, а плитка получает нейтральное имя.
        self.assertEqual(self.window(period="daily"), {
            "kind": "daily", "name": "Plan", "used_percentage": 100, "resets_at": RESETS})

    def test_percent_is_rounded_and_clamped(self):
        for value, expected in ((0, 0), (0.0, 0), (0.4, 0), (0.5, 1), (41.5, 42), (42, 42), (99.6, 100),
                                (100.0, 100), (150, 100), (1e300, 100), (-3, 0), (-0.2, 0)):
            with self.subTest(value=value):
                self.assertEqual(self.window(usedPercent=value)["used_percentage"], expected)
                self.assertIs(type(self.window(usedPercent=value)["used_percentage"]), int)

    def test_reset_time_needs_a_zone_and_the_future(self):
        for value, expected in (("2026-12-17T13:10:31Z", RESETS), ("2026-12-17T13:10:31.250Z", RESETS),
                                ("2026-12-17T15:10:31+02:00", RESETS), ("2026-12-17T13:10:31", None),
                                ("2026-12-09T09:00:00Z", None), ("2026-12-17", None), ("soon", None),
                                ("9999-12-31T23:59:59Z", None), (iso(NOW + 400 * DAY), None),
                                (RESETS, None), (None, None), (..., None)):
            with self.subTest(value=value):
                window = self.window(resetsAt=value)
                self.assertEqual(window.get("resets_at"), expected)
                # Непригодный срок не попадает в файл вовсе, а не попадает туда нулём.
                self.assertEqual("resets_at" in window, expected is not None)

    def test_reset_time_is_no_further_than_its_period_reaches(self):
        # Месячное окно, начавшееся только что, кончается не дальше чем через 31 день, недельное —
        # через 7; день сверху — запас на часы. Срок дальше этого — не срок этого окна.
        for period, days, kept in (("monthly", 31, True), ("monthly", 33, False), ("weekly", 7, True),
                                   ("weekly", 9, False), ("daily", 300, True), ("daily", 400, False)):
            with self.subTest(period=period, days=days):
                window = self.window(period=period, resetsAt=iso(NOW + days * DAY))
                self.assertEqual(window.get("resets_at"), NOW + days * DAY if kept else None)

    def test_plan_name_is_cleaned_or_left_out(self):
        for value, expected in (("Team", "Team"), ("  SuperGrok\n\tHeavy\x07 ", "SuperGrok Heavy"),
                                ("x" * 60, "x" * 40), ("someone@example.com", None), ("", None),
                                (None, None), (7, None), (..., None)):
            with self.subTest(value=value):
                record, _, _ = mcpbar_grok.grok_limits_record(reply(plan=value), NOW)
                self.assertEqual(record.get("plan"), expected)
                self.assertEqual("plan" in record, expected is not None)

    def test_budget_stays_far_under_the_app_deadline(self):
        # BackendCommand.deadline у лимитов — 120 с. Живой ответ занял 5 с: запас вчетверо, и
        # даже с двумя паузами на остановку опрос кончается задолго до дедлайна приложения.
        self.assertGreaterEqual(mcpbar_grok.GROK_TIMEOUT, 15)
        self.assertLess(mcpbar_grok.GROK_TIMEOUT + 2 * mcpbar_antigravity.AGY_KILL_GRACE, 40)


class FindGrok(unittest.TestCase):
    def test_first_executable_candidate_wins_then_path(self):
        with tempfile.TemporaryDirectory() as directory:
            missing, plain, runnable = (os.path.join(directory, name) for name in ("missing", "plain", "grok"))
            for path, mode in ((plain, 0o600), (runnable, 0o700)):
                with open(path, "w") as fh:
                    fh.write("#!/bin/sh\n")
                os.chmod(path, mode)
            os.mkdir(os.path.join(directory, "dir"))
            candidates = (missing, plain, os.path.join(directory, "dir"), runnable)
            with mock.patch.object(mcpbar_grok, "GROK_CANDIDATES", candidates), \
                    mock.patch("shutil.which", return_value="/elsewhere/grok"):
                self.assertEqual(mcpbar_grok.find_grok(), runnable)
            with mock.patch.object(mcpbar_grok, "GROK_CANDIDATES", candidates[:3]), \
                    mock.patch("shutil.which", return_value="/elsewhere/grok"):
                self.assertEqual(mcpbar_grok.find_grok(), "/elsewhere/grok")
            with mock.patch.object(mcpbar_grok, "GROK_CANDIDATES", candidates[:3]), \
                    mock.patch("shutil.which", return_value=None):
                self.assertEqual(mcpbar_grok.find_grok(), "")

    def test_candidates_are_the_known_install_places(self):
        self.assertEqual(mcpbar_grok.GROK_CANDIDATES, (
            os.path.join(mcpbar.HOME, ".local", "bin", "grok"), "/opt/homebrew/bin/grok", "/usr/local/bin/grok"))


if __name__ == "__main__":
    unittest.main(verbosity=2)
