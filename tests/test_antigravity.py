#!/usr/bin/env python3
"""Команда `antigravity-limits`: квота Antigravity из `agy usage --json` → antigravity/limits.json.

Настоящий agy здесь не запускается никогда: каждый случай подставляет свой исполняемый файл
(`#!/usr/bin/python3` во временном каталоге), а `find_agy` без подстановки возвращает "".
Корень состояния тоже временный — настоящий ~/.claude/control-bar/antigravity не трогается.
"""

import calendar
import contextlib
import io
import json
import os
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "scripts"))

import mcpbar  # noqa: E402
import mcpbar_antigravity  # noqa: E402

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
NOW = calendar.timegm((2026, 12, 9, 10, 0, 0))            # 1796810400
FIVE_HOURS_LATER = calendar.timegm((2026, 12, 9, 15, 0, 0))
WEEK_LATER = calendar.timegm((2026, 12, 16, 10, 0, 0))
# Отказ agy 1.5.27 дословно (снят 09.12.2026): в нём есть и «eligibility check failed», и
# «not eligible», поэтому он проверяет порядок категорий, а не только их подстроки.
REGION_REFUSAL = ("Error: Eligibility check failed: Your current account is not eligible for "
                  "Antigravity, because it is not currently available in your location.\n")


def reply(groups, **command):
    """Ответ `agy usage --json` в форме, восстановленной по бинарю agy 1.5.27."""
    body = {"name": "usage", "data": {"groups": groups}}
    body.update(command)
    return {"conversation_id": "", "status": "SUCCESS", "response": "Quota:\n",
            "duration_seconds": 0, "num_turns": 0, "command": body}


def bucket(name, fraction=None, **fields):
    found = {"name": name}
    if fraction is not None:
        found["remaining_fraction"] = fraction
    found.update(fields)
    return found


SUCCESS = reply([{"name": "Gemini", "buckets": [
    bucket("Gemini Pro", 0.800000011920929, id="gemini-pro", window="5h0m0s",
           reset_time="2026-12-09T15:00:00Z"),
    bucket("Flash", 0.5, id="flash", window="168h0m0s", reset_time="2026-12-16T10:00:00Z"),
]}])


class AntigravityCase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.root = os.path.join(self.tmp, "control-bar")
        for patch in (mock.patch.object(mcpbar, "ROOT", self.root),
                      mock.patch("time.time", return_value=NOW),
                      # Без своей подстановки случай видит «agy нет», а не настоящий agy.
                      mock.patch.object(mcpbar_antigravity, "find_agy", return_value="")):
            patch.start()
            self.addCleanup(patch.stop)
        self.argv_file = os.path.join(self.tmp, "argv.json")

    @property
    def limits(self):
        return os.path.join(self.root, "antigravity", "limits.json")

    @property
    def status_file(self):
        return os.path.join(self.root, "antigravity", "limits-status.json")

    def status(self):
        with open(self.status_file) as fh:
            return json.load(fh)

    def agy(self, stdout=b"", stderr=b"", code=0, body=None):
        """Подставной agy: записывает argv и печатает заданное с заданным кодом выхода."""
        if isinstance(stdout, dict):
            stdout = json.dumps(stdout)
        if isinstance(stdout, str):
            stdout = stdout.encode()
        if isinstance(stderr, str):
            stderr = stderr.encode()
        binary = os.path.join(self.tmp, "agy")
        if body is None:
            body = (f"with open({self.argv_file!r}, 'w') as fh:\n"
                    "    json.dump(sys.argv[1:], fh)\n"
                    f"sys.stdout.buffer.write({stdout!r})\n"
                    "sys.stdout.flush()\n"
                    f"sys.stderr.buffer.write({stderr!r})\n"
                    "sys.stderr.flush()\n"
                    f"sys.exit({code})\n")
        with open(binary, "w") as fh:
            fh.write("#!/usr/bin/python3\nimport json, os, sys, time\n" + body)
        os.chmod(binary, 0o700)
        mcpbar_antigravity.find_agy.return_value = binary
        return binary

    def previous_figures(self):
        """Прежние цифры на диске — их сбой обязан оставить байт в байт."""
        mcpbar.write_json(self.limits, {"ts": NOW - 900, "source": "agy-usage", "windows": [
            {"kind": "old", "name": "Old", "used_percentage": 40}]}, mode=0o600)
        with open(self.limits, "rb") as fh:
            return fh.read()

    def figures_bytes(self):
        with open(self.limits, "rb") as fh:
            return fh.read()


class FetchAntigravityLimits(AntigravityCase):
    def test_success_writes_percent_windows_and_ok_status(self):
        self.agy(SUCCESS)
        self.assertEqual(mcpbar_antigravity.fetch_antigravity_limits(), "ok")
        with open(self.argv_file) as fh:
            self.assertEqual(json.load(fh), ["--log-file", "/dev/null", "usage", "--json"])
        with open(self.limits) as fh:
            self.assertEqual(json.load(fh), {"ts": NOW, "source": "agy-usage", "windows": [
                # Корзина семейства Gemini с пятичасовым окном называется по правилу T3 Code.
                {"kind": "gemini-pro", "name": "Gemini · 5-hour", "used_percentage": 20,
                 "resets_at": FIVE_HOURS_LATER, "window_minutes": 300},
                {"kind": "flash", "name": "Flash", "used_percentage": 50,
                 "resets_at": WEEK_LATER, "window_minutes": 10080},
            ]})
        self.assertEqual(self.status(), {"ts": NOW, "provider": "antigravity", "state": "ok", "detail": ""})
        for path in (self.limits, self.status_file):
            self.assertEqual(stat.S_IMODE(os.stat(path).st_mode), 0o600, path)
        # Оба каталога: makedirs со своим mode закрывает только последний в пути.
        for directory in (self.root, os.path.dirname(self.limits)):
            self.assertEqual(stat.S_IMODE(os.stat(directory).st_mode), 0o700, directory)

        # Артефакт для swift-стороны шва: model-проверка разбирает ровно этот файл.
        os.makedirs(os.path.join(REPO, "build", "seam"), exist_ok=True)
        shutil.copyfile(self.limits, os.path.join(REPO, "build", "seam", "antigravity-limits.json"))

    def test_amount_only_and_disabled_buckets_are_not_bars(self):
        self.previous_figures()
        self.agy(reply([{"name": "Gemini", "buckets": [
            bucket("Credits", remaining_amount=120),
            bucket("Retired", 0.3, disabled=True),
        ]}]))
        self.assertEqual(mcpbar_antigravity.fetch_antigravity_limits(), "empty amount_only")
        self.assertEqual((self.status()["state"], self.status()["detail"]), ("empty", "amount_only"))
        # Полный ответ без процентов делает старые полоски ложью.
        self.assertFalse(os.path.exists(self.limits))
        # Отключённая корзина не полоска и не «счётчик»: одна она — это «окон нет».
        self.assertEqual(mcpbar_antigravity.antigravity_limits_record(
            {"groups": [{"name": "G", "buckets": [bucket("Retired", 0.3, disabled=True)]}]}, NOW),
            (None, "empty", "no_windows"))
        # Swift подбирает фразу и по категориям empty: новая категория без строки в EMPTY_DETAILS
        # разошлась бы с ним молча.
        produced = {mcpbar_antigravity.antigravity_limits_record({"groups": groups}, NOW)[2] for groups in (
            [], [{"name": "G", "buckets": [bucket("Credits", remaining_amount=1)]}])}
        self.assertEqual(produced, set(mcpbar_antigravity.EMPTY_DETAILS))

    def test_null_or_empty_groups_mean_no_windows(self):
        cases = {
            "null": reply(None),
            "empty list": reply([]),
            "null buckets": reply([{"name": "Gemini", "buckets": None}]),
            "data as a JSON string": {"status": "SUCCESS",
                                      "command": {"name": "usage", "data": json.dumps({"groups": []})}},
        }
        for label, answer in cases.items():
            with self.subTest(label):
                self.previous_figures()
                self.agy(answer)
                mcpbar_antigravity.fetch_antigravity_limits()
                self.assertEqual((self.status()["state"], self.status()["detail"]), ("empty", "no_windows"))
                self.assertFalse(os.path.exists(self.limits))

    def test_region_refusal_keeps_figures_and_stores_only_the_category(self):
        before = self.previous_figures()
        self.agy(stdout=b"", stderr=REGION_REFUSAL, code=1)
        self.assertEqual(mcpbar_antigravity.fetch_antigravity_limits(), "failed region_unavailable")
        self.assertEqual(self.figures_bytes(), before)
        self.assertEqual(self.status(), {"ts": NOW, "provider": "antigravity",
                                         "state": "failed", "detail": "region_unavailable"})
        with open(self.status_file) as fh:
            self.assertNotIn("eligibility", fh.read().lower())
        self.assertEqual(stat.S_IMODE(os.stat(self.status_file).st_mode), 0o600)

        # Артефакт для swift-стороны шва: по нему Swift выбирает фразу про регион.
        os.makedirs(os.path.join(REPO, "build", "seam"), exist_ok=True)
        shutil.copyfile(self.status_file, os.path.join(REPO, "build", "seam", "antigravity-limits-status.json"))

    def test_failure_texts_map_to_categories(self):
        table = [
            ("region_unavailable", "Not currently available in your location"),
            ("region_unavailable", "Antigravity is not available in your location."),
            ("region_unavailable", "Sorry, not available in your region"),
            ("region_unavailable", "This product is not available in your country"),
            ("region_unavailable", REGION_REFUSAL),
            ("unsupported_auth", "Account quota and AI credits require a Google sign-in"),
            ("ineligible", "Error: Eligibility check failed: account is restricted"),
            ("ineligible", "Your account is not eligible for Antigravity"),
            ("not_signed_in", "Authentication failed: token expired"),
            ("not_signed_in", "You are not logged in"),
            ("not_signed_in", "Not signed in"),
            ("not_signed_in", "Please sign in to continue"),
            ("not_signed_in", "Please log in first"),
            ("not_signed_in", "Login required"),
            ("no_license", "This account does not hold a valid license"),
            ("no_license", "rpc error: code = PERMISSION_DENIED"),
            ("no_quota", "No quota summary is available for this account"),
            ("backend_unavailable", "The quota backend is unavailable right now"),
            # Так agy сдаётся сам, когда сервер Google не ответил на проверку входа: это сбой
            # связи, а не выход из аккаунта, поэтому не «войдите заново».
            ("timeout", "Error: timed out waiting for authentication"),
            ("cli_error", "segfault"),
            ("cli_error", ""),
        ]
        for expected, text in table:
            with self.subTest(text=text):
                self.assertEqual(mcpbar_antigravity.classify_agy_failure(text), expected)
        # Отказ по региону несёт и «Eligibility check failed»: проверка порядка, а не подстроки.
        self.assertNotEqual(mcpbar_antigravity.classify_agy_failure(REGION_REFUSAL), "ineligible")
        # Swift подбирает фразу по FAILED_DETAILS: категория вне списка осталась бы без своей фразы.
        phrased = {category for category, _ in mcpbar_antigravity.FAILURE_PHRASES}
        self.assertEqual(phrased | {"cli_error", "timeout", "invalid_reply", "not_installed"},
                         set(mcpbar_antigravity.FAILED_DETAILS))

        # Поле `error` из JSON в stdout — тоже текст отказа. При коде 0 оно засчитывается, только
        # если узнано; неузнанное — это ответ, который приложение не умеет читать.
        for code, stdout, stderr, expected in (
                (1, {"status": "ERROR", "error": "Not logged in"}, "", "not_signed_in"),
                (2, "", "segfault", "cli_error"),
                (0, {"status": "ERROR", "error": "No quota summary is available"}, "", "no_quota"),
                (0, {"status": "ERROR", "error": "segfault"}, "", "invalid_reply"),
                (0, {"status": "ERROR"}, REGION_REFUSAL, "invalid_reply")):
            with self.subTest(code=code, stdout=stdout):
                self.agy(stdout, stderr, code)
                mcpbar_antigravity.fetch_antigravity_limits()
                self.assertEqual((self.status()["state"], self.status()["detail"]), ("failed", expected))

    def test_unreadable_success_is_invalid_reply(self):
        cases = {
            "not JSON": "Quota: plenty",
            "status ERROR": {"status": "ERROR"},
            "another command": reply([], name="credits"),
            "empty stdout": "",
            "groups as a string": reply("Gemini"),
            "group not an object": reply([1]),
            "buckets as a string": reply([{"name": "Gemini", "buckets": "Pro"}]),
            "bucket not an object": reply([{"name": "Gemini", "buckets": ["Pro"]}]),
            "data neither object nor JSON": {"status": "SUCCESS", "command": {"name": "usage", "data": "{"}},
            # agy always writes `groups` and `buckets` (no omitempty on either) and one of the two
            # figures in every bucket: a missing key is another schema, not "no quotas".
            "data without groups": {"status": "SUCCESS", "command": {"name": "usage", "data": {}}},
            "groups renamed": {"status": "SUCCESS", "command": {"name": "usage", "data": {
                "quota_groups": [{"name": "Gemini", "buckets": [bucket("Pro", 0.2)]}]}}},
            "group without buckets": reply([{"name": "Gemini"}]),
            "buckets renamed": reply([{"name": "Gemini", "quota_buckets": [bucket("Pro", 0.2)]}]),
            "bucket without either figure": reply([{"name": "Gemini", "buckets": [
                {"name": "Pro", "remainingFraction": 0.2}]}]),
        }
        before = self.previous_figures()
        for label, stdout in cases.items():
            with self.subTest(label):
                self.agy(stdout)
                self.assertEqual(mcpbar_antigravity.fetch_antigravity_limits(), "failed invalid_reply")
                self.assertEqual((self.status()["state"], self.status()["detail"]), ("failed", "invalid_reply"))
                self.assertEqual(self.figures_bytes(), before)

    def test_oversized_stdout_is_invalid_reply(self):
        answer = json.dumps(SUCCESS)
        padded = answer + " " * (mcpbar_antigravity.AGY_STDOUT_LIMIT - len(answer) + 1)
        self.agy(padded)
        self.assertEqual(mcpbar_antigravity.fetch_antigravity_limits(), "failed invalid_reply")

    def test_spinner_line_before_json_is_tolerated(self):
        self.agy("Loading…\n" + json.dumps(SUCCESS) + "\n")
        self.assertEqual(mcpbar_antigravity.fetch_antigravity_limits(), "ok")
        with open(self.limits) as fh:
            self.assertEqual([w["used_percentage"] for w in json.load(fh)["windows"]], [20, 50])

    def test_missing_agy_never_runs_anything(self):
        before = self.previous_figures()
        mcpbar_antigravity.find_agy.return_value = ""
        with mock.patch.object(subprocess, "Popen") as popen:
            self.assertEqual(mcpbar_antigravity.fetch_antigravity_limits(), "failed not_installed")
        popen.assert_not_called()
        self.assertEqual((self.status()["state"], self.status()["detail"]), ("failed", "not_installed"))
        self.assertEqual(self.figures_bytes(), before)

    def test_launch_error_is_cli_error(self):
        mcpbar_antigravity.find_agy.return_value = os.path.join(self.tmp, "gone")
        self.assertEqual(mcpbar_antigravity.fetch_antigravity_limits(), "failed cli_error")

    def test_hung_agy_is_stopped_within_its_budget(self):
        pids = os.path.join(self.tmp, "pids")
        # Потомок наследует stdout и держит его открытым: пайп ждал бы его до конца сна.
        self.agy(body=f'''
child = os.fork()
if child == 0:
    time.sleep(30)
    os._exit(0)
with open({pids!r}, "w") as fh:
    fh.write("%d %d %d" % (os.getpid(), child, os.getpgrp()))
time.sleep(30)
''')
        started = time.monotonic()
        try:
            # 2 с, а не 0.5: подставной agy — это холодный запуск /usr/bin/python3 (около 0.3 с на
            # свободной машине) плюс fork. На загруженной машине он не успевал записать pids до
            # остановки, и тест падал при исправном коде.
            with mock.patch.object(mcpbar_antigravity, "AGY_TIMEOUT", 2):
                result = mcpbar_antigravity.fetch_antigravity_limits()
            self.assertLess(time.monotonic() - started, 5)
            self.assertEqual(result, "failed timeout")
            self.assertEqual((self.status()["state"], self.status()["detail"]), ("failed", "timeout"))
            with open(pids) as fh:
                leader, child, group = (int(part) for part in fh.read().split())
            # Своя группа — то, чем killpg достаёт потомка. Без неё killpg не находит группу, ошибка
            # глотается, и оба процесса переживают таймаут.
            self.assertEqual(group, leader)
            # Каждый процесс отдельно. Сироту подбирает launchd: даём ему мгновение, а не считаем
            # зомби живым.
            deadline = time.monotonic() + 3
            for pid in (leader, child):
                while True:
                    try:
                        os.kill(pid, 0)
                    except ProcessLookupError:
                        break
                    if time.monotonic() > deadline:
                        self.fail(f"agy process {pid} is still alive")
                    time.sleep(0.05)
        finally:
            if os.path.exists(pids):
                with open(pids) as fh:
                    # Только agy и его потомок: третье число — группа, и при сломанной группе это
                    # группа самого прогона тестов.
                    for pid in fh.read().split()[:2]:
                        try:
                            os.kill(int(pid), 9)
                        except (ProcessLookupError, ValueError):
                            pass

    def test_stopping_a_group_of_zombies_is_still_a_timeout(self):
        # macOS отвечает EPERM на killpg группы, где остались одни зомби: лидера мы уже подобрали,
        # потомка launchd ещё нет. Это не отказ agy, а та же остановка по таймауту.
        self.agy(body="time.sleep(30)\n")
        real_killpg = os.killpg
        calls = []

        def killpg(pid, sig):
            calls.append(sig)
            if len(calls) == 1:
                real_killpg(pid, signal.SIGKILL)
            raise PermissionError(1, "Operation not permitted")

        with mock.patch.object(mcpbar_antigravity, "AGY_TIMEOUT", 1), \
                mock.patch.object(mcpbar_antigravity.os, "killpg", side_effect=killpg):
            self.assertEqual(mcpbar_antigravity.fetch_antigravity_limits(), "failed timeout")
        self.assertEqual(calls, [signal.SIGTERM, signal.SIGKILL])

    def test_reason_after_long_warnings_is_still_read(self):
        # Причину agy печатает последней строкой; предупреждения до неё не должны её вытеснить.
        noise = "warning: something verbose\n" * 400
        self.agy(stderr=noise + REGION_REFUSAL + "\n", code=1)
        self.assertGreater(len(noise), mcpbar_antigravity.AGY_STDERR_LIMIT)
        self.assertEqual(mcpbar_antigravity.fetch_antigravity_limits(), "failed region_unavailable")

    def test_email_never_reaches_disk(self):
        email = "someone@example.com"
        answer = reply([{"name": "Team " + email, "buckets": [
            bucket(email, 0.4, id=email, reset_time="2026-12-09T15:00:00Z")]}])
        answer["response"] = "Signed in as " + email
        self.agy(answer, stderr="account " + email)
        self.assertEqual(mcpbar_antigravity.fetch_antigravity_limits(), "ok")
        with open(self.limits) as fh:
            self.assertEqual([w["name"] for w in json.load(fh)["windows"]], ["Quota"])
        self.agy(stdout={"status": "ERROR", "error": email + " is not signed in", "response": email},
                 stderr=email + " is not signed in", code=1)
        self.assertEqual(mcpbar_antigravity.fetch_antigravity_limits(), "failed not_signed_in")
        written = os.listdir(os.path.dirname(self.limits))
        self.assertEqual(sorted(written), ["limits-status.json", "limits.json"])
        for name in written:
            with open(os.path.join(os.path.dirname(self.limits), name)) as fh:
                self.assertNotIn("@", fh.read(), name)

    def test_command_exits_zero_for_every_categorised_outcome(self):
        outcomes = (
            ("region", dict(stdout=b"", stderr=REGION_REFUSAL, code=1), "region_unavailable"),
            ("ok", dict(stdout=SUCCESS), ""),
            ("empty", dict(stdout=reply([])), "no_windows"),
            ("unreadable", dict(stdout="nope"), "invalid_reply"),
            ("crash", dict(stderr="segfault", code=139), "cli_error"),
        )
        for label, run, detail in outcomes:
            with self.subTest(label), contextlib.redirect_stdout(io.StringIO()):
                self.agy(**run)
                self.assertEqual(mcpbar.main(["antigravity-limits"]), 0)
                self.assertEqual(self.status()["detail"], detail)
        mcpbar_antigravity.find_agy.return_value = ""
        with contextlib.redirect_stdout(io.StringIO()) as printed:
            self.assertEqual(mcpbar.main(["antigravity-limits"]), 0)
        self.assertEqual(printed.getvalue().strip(), "failed not_installed")


class AntigravityRecord(unittest.TestCase):
    """Разбор ответа без запуска: строгая форма, имена, проценты, длительности, сроки."""

    def windows(self, buckets, groups=None):
        record, state, detail = mcpbar_antigravity.antigravity_limits_record(
            {"groups": groups if groups is not None else [{"name": "Gemini", "buckets": buckets}]}, NOW)
        self.assertEqual((state, detail), ("ok", ""))
        return record["windows"]

    def test_names_are_cleaned_and_unique(self):
        windows = self.windows(None, groups=[
            {"name": "Gemini", "buckets": [
                bucket("  Gemini\n\tPro\x07 ‮", 0.5, id="pro"),
                bucket("x" * 60, 0.5),
                bucket("Flash", 0.5, id="has space"),
            ]},
            {"name": "Claude", "buckets": [
                bucket("Gemini Pro", 0.5, id="pro"),
                bucket("Flash", 0.5),
                bucket("Flash", 0.5),
                bucket(None, 0.5),
            ]},
        ])
        self.assertEqual([w["name"] for w in windows], [
            "Gemini Pro", "x" * 40, "Flash", "Claude · Gemini Pro", "Claude · Flash",
            "Claude · Flash 2", "Quota"])
        self.assertEqual([w["kind"] for w in windows], [
            "pro", "gemini-" + "x" * 40, "gemini-flash", "pro#2", "claude-flash", "claude-flash#2",
            "claude-quota"])
        for window in windows:
            self.assertRegex(window["kind"], r"^[A-Za-z0-9._:#-]{1,67}$")

    def test_window_strings_become_minutes_only_when_certain(self):
        for value, expected in (("5h0m0s", 300), ("168h0m0s", 10080), ("PT5H", 300), ("P7D", 10080),
                                ("5h", 300), ("7d", 10080), ("5 hours", 300), ("90m", 90),
                                ("2 weeks", 20160), ("PT90M", 90), ("weekly", 10080),
                                ("Weekly", None), ("90s", None), ("1m30s", None), ("0h0m0s", None),
                                ("P", None), ("", None), (None, None), (300, None)):
            with self.subTest(value=value):
                self.assertEqual(mcpbar_antigravity.window_minutes(value), expected)
        # Неоднозначное окно не попадает в файл вовсе, а не попадает туда нулём.
        self.assertNotIn("window_minutes", self.windows([bucket("Pro", 0.5, window="90s")])[0])

    def test_known_families_name_their_five_hour_and_weekly_tiles(self):
        # Форма корзин — та, что T3 Code читает у того же сервиса Google: id с приставкой
        # семейства, окно «5h» или «weekly».
        windows = self.windows(None, groups=[
            {"name": "Gemini models", "buckets": [
                bucket("Requests", 0.8, id="gemini-pro-5h", window="5h"),
                bucket("Requests", 0.5, id="gemini-pro-weekly", window="weekly"),
                bucket("Daily cap", 0.5, id="gemini-pro-daily", window="24h"),
            ]},
            {"name": "Argon tier", "buckets": [bucket("A", 0.5, id="gemini-argon-5h", window="5h0m0s")]},
            # Имя группы с e-mail не попадает в подпись: вместо него слово семейства.
            {"name": "someone@example.com", "buckets": [
                bucket("C", 0.5, id="gemini-carbon-weekly", window="168h0m0s")]},
            {"name": "Third party", "buckets": [bucket("X", 0.5, id="3p-weekly", window="weekly")]},
            {"name": "Mystery", "buckets": [bucket("Mystery Pro", 0.5, id="other-5h", window="5h")]},
            {"name": "G" * 60, "buckets": [bucket("L", 0.5, id="gemini-argon-weekly", window="weekly")]},
        ])
        self.assertEqual([(w["kind"], w["name"], w.get("window_minutes")) for w in windows], [
            ("gemini-pro-5h", "Gemini · 5-hour", 300),
            ("gemini-pro-weekly", "Gemini · Weekly", 10080),
            # Окно другой длины: семейство известно, но подписи «5-hour»/«Weekly» ему не подходят.
            ("gemini-pro-daily", "Daily cap", 1440),
            ("gemini-argon-5h", "Argon tier · 5-hour", 300),
            ("gemini-carbon-weekly", "Gemini Carbon · Weekly", 10080),
            ("3p-weekly", "Claude & GPT (shared) · Weekly", 10080),
            # Незнакомая приставка: имя корзины остаётся каким было.
            ("other-5h", "Mystery Pro", 300),
            ("gemini-argon-weekly", "G" * 31 + " · Weekly", 10080),
        ])
        for window in windows:
            self.assertLessEqual(len(window["name"]), mcpbar_antigravity.NAME_LIMIT)

    def test_a_second_bucket_of_one_family_and_window_keeps_its_own_name(self):
        windows = self.windows([
            bucket("Pro", 0.5, id="gemini-pro-5h", window="5h"),
            bucket("Flash", 0.5, id="gemini-flash-5h", window="5h"),
            bucket("Gemini · 5-hour", 0.5, id="gemini-lite-5h", window="5h"),
        ])
        self.assertEqual([w["name"] for w in windows],
                         ["Gemini · 5-hour", "Flash", "Gemini · Gemini · 5-hour"])

    def test_untouched_quota_has_no_reset(self):
        five_hours, week = 300 * 60, 10080 * 60

        def stamp(epoch):
            return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(epoch))

        table = [
            # (подпись, остаток, окно, срок сброса, остаётся ли он в файле)
            ("untouched 5h", 1, "5h", NOW + five_hours, False),
            ("untouched weekly", 1, "weekly", NOW + week, False),
            ("untouched, float32 noise", 1.0000001, "5h", NOW + five_hours, False),
            ("untouched, a minute late", 1, "5h", NOW + five_hours + 60, False),
            ("untouched, a minute early", 1, "5h", NOW + five_hours - 60, False),
            ("full, but the reset is a real one", 1, "5h", NOW + five_hours - 61, True),
            ("full, reset later than a fresh window", 1, "5h", NOW + five_hours + 61, True),
            ("touched", 0.9, "5h", NOW + five_hours, True),
            ("almost full", 0.999, "5h", NOW + five_hours, True),
            ("no window length", 1, None, NOW + five_hours, True),
            ("unreadable window length", 1, "90s", NOW + five_hours, True),
        ]
        for label, fraction, window, reset, kept in table:
            with self.subTest(label):
                fields = {"reset_time": stamp(reset)}
                if window is not None:
                    fields["window"] = window
                found = self.windows([bucket("Pro", fraction, **fields)])[0]
                self.assertEqual(found.get("resets_at"), reset if kept else None)
                self.assertEqual("resets_at" in found, kept)
        # T3 Code оставляет срок корзине с описанием: описание значит, что сервер сказал о ней
        # что-то своё, и срок может быть настоящим.
        described = self.windows([bucket("Pro", 1, window="5h", reset_time=stamp(NOW + five_hours),
                                         description="Resets every 5 hours")])[0]
        self.assertEqual(described["resets_at"], NOW + five_hours)
        # Пустое описание — то же, что его нет: сервис пустое поле не присылает вовсе.
        blank = self.windows([bucket("Pro", 1, window="5h", reset_time=stamp(NOW + five_hours),
                                     description="")])[0]
        self.assertNotIn("resets_at", blank)

    def test_reset_time_needs_a_zone_and_the_future(self):
        windows = self.windows([
            bucket("Zoneless", 0.5, reset_time="2026-12-09T15:00:00"),
            bucket("Past", 0.5, reset_time="2026-12-09T09:00:00Z"),
            bucket("Offset", 0.5, reset_time="2026-12-09T17:00:00+02:00"),
        ])
        self.assertEqual([w.get("resets_at") for w in windows], [None, None, FIVE_HOURS_LATER])
        self.assertNotIn("resets_at", windows[0])

    def test_fraction_bounds(self):
        windows = self.windows([
            bucket("Over by float noise", 1.0000001),
            bucket("Under by float noise", -1e-7),
            bucket("Too large", 1.5),
            bucket("Negative", -0.5),
            bucket("NaN", float("nan")),
            bucket("Infinity", float("inf")),
            bucket("Bool", True),
            bucket("String", "0.5"),
        ])
        self.assertEqual([(w["name"], w["used_percentage"]) for w in windows],
                         [("Over by float noise", 0), ("Under by float noise", 100)])

    def test_missing_keys_are_another_schema(self):
        invalid = (None, "failed", "invalid_reply")
        for label, data in (
                ("no groups", {}),
                ("group without buckets", {"groups": [{"name": "G"}]}),
                ("bucket without either figure", {"groups": [{"name": "G", "buckets": [{"name": "Pro"}]}]}),
                ("amount that is not a number", {"groups": [{"name": "G", "buckets": [
                    {"name": "Pro", "remaining_amount": "12"}]}]})):
            with self.subTest(label):
                self.assertEqual(mcpbar_antigravity.antigravity_limits_record(data, NOW), invalid)
        # Отключённая корзина пропускается до любой проверки цифр, а значение вне диапазона —
        # это корзина, которую нельзя нарисовать, а не другая схема.
        self.assertEqual(mcpbar_antigravity.antigravity_limits_record(
            {"groups": [{"name": "G", "buckets": [{"name": "Off", "disabled": True}]}]}, NOW),
            (None, "empty", "no_windows"))
        self.assertEqual(self.windows([bucket("Pro", 0.5), bucket("Odd", 1.5)])[0]["name"], "Pro")

    def test_budget_stays_under_the_app_deadline(self):
        # BackendCommand.deadline у лимитов — 120 с: собственный таймаут обязан успеть раньше.
        # И он длиннее собственного ожидания agy (около 30 с) на вход в Google: иначе мы
        # останавливаем agy за миг до того, как он напишет причину, и вместо неё пишем timeout.
        self.assertGreaterEqual(mcpbar_antigravity.AGY_TIMEOUT, 40)
        self.assertLess(mcpbar_antigravity.AGY_TIMEOUT + 2 * mcpbar_antigravity.AGY_KILL_GRACE + 5, 120)


class FindAgy(unittest.TestCase):
    def test_first_executable_candidate_wins_then_path(self):
        with tempfile.TemporaryDirectory() as directory:
            missing, plain, runnable = (os.path.join(directory, name) for name in ("missing", "plain", "agy"))
            for path, mode in ((plain, 0o600), (runnable, 0o700)):
                with open(path, "w") as fh:
                    fh.write("#!/bin/sh\n")
                os.chmod(path, mode)
            os.mkdir(os.path.join(directory, "dir"))
            os.chmod(os.path.join(directory, "dir"), 0o700)
            candidates = (missing, plain, os.path.join(directory, "dir"), runnable)
            with mock.patch.object(mcpbar_antigravity, "AGY_CANDIDATES", candidates), \
                    mock.patch("shutil.which", return_value="/elsewhere/agy"):
                self.assertEqual(mcpbar_antigravity.find_agy(), runnable)
            with mock.patch.object(mcpbar_antigravity, "AGY_CANDIDATES", candidates[:3]), \
                    mock.patch("shutil.which", return_value="/elsewhere/agy"):
                self.assertEqual(mcpbar_antigravity.find_agy(), "/elsewhere/agy")
            with mock.patch.object(mcpbar_antigravity, "AGY_CANDIDATES", candidates[:3]), \
                    mock.patch("shutil.which", return_value=None):
                self.assertEqual(mcpbar_antigravity.find_agy(), "")

    def test_candidates_are_the_known_install_places(self):
        self.assertEqual(mcpbar_antigravity.AGY_CANDIDATES, (
            os.path.join(mcpbar.HOME, ".local", "bin", "agy"), "/opt/homebrew/bin/agy", "/usr/local/bin/agy"))


if __name__ == "__main__":
    unittest.main(verbosity=2)
