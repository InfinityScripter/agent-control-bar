#!/usr/bin/env python3
"""Тесты разбора и переключателей.

Запуск: /usr/bin/python3 -m unittest discover -s tests -v
Каждый случай здесь — реальная ошибка, на которую наступили при разработке.
"""

import glob
import base64
import hashlib
import contextlib
import io
import json
import os
import plistlib
import shutil
import socket
import stat
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "scripts"))

import mcpbar  # noqa: E402
import mcpbar_codex  # noqa: E402


def home(name):
    """Модуль, где живёт имя: Codex-половина скрипта переехала в mcpbar_codex.py, и подменять
    её пути и функции надо там, где их читают."""
    return mcpbar_codex if name in vars(mcpbar_codex) and name not in vars(mcpbar) else mcpbar


class ParseListLine(unittest.TestCase):
    def test_обычный_сервер(self):
        got = mcpbar.parse_list_line("wiki: npx -y @modelcontextprotocol/server-wiki - ✔ Connected")
        self.assertEqual(got["name"], "wiki")
        self.assertEqual(got["state"], mcpbar.OK)

    def test_имя_с_двоеточиями_не_режется(self):
        """plugin:figma:figma по первому двоеточию превращался в «plugin»."""
        got = mcpbar.parse_list_line("plugin:figma:figma: https://mcp.figma.com/mcp (HTTP) - ✔ Connected")
        self.assertEqual(got["name"], "plugin:figma:figma")

    def test_имя_с_пробелом(self):
        got = mcpbar.parse_list_line("claude.ai Google Calendar: https://x/mcp/v1 - ✔ Connected")
        self.assertEqual(got["name"], "claude.ai Google Calendar")

    def test_команда_с_дефисами_не_ломает_статус(self):
        """У одного сервера команда запуска длиной 1400 символов и полна « - »."""
        command = "node -e const a=1-2; const b=3 - 4; process.exit(0)"
        got = mcpbar.parse_list_line(f"weird: {command} - ✘ Failed to connect")
        self.assertEqual(got["name"], "weird")
        self.assertEqual(got["state"], mcpbar.FAILED)
        self.assertEqual(got["status"], "✘ Failed to connect")

    def test_ожидает_одобрения(self):
        got = mcpbar.parse_list_line("proj: npx thing - ⏸ Pending approval")
        self.assertEqual(got["state"], mcpbar.PENDING)

    def test_мусорные_строки_отбрасываются(self):
        self.assertIsNone(mcpbar.parse_list_line("Checking MCP server health…"))
        self.assertIsNone(mcpbar.parse_list_line(""))


class Classify(unittest.TestCase):
    def test_разделение_по_источникам(self):
        local = {"wiki"}
        self.assertEqual(mcpbar.classify("wiki", local), "user")
        self.assertEqual(mcpbar.classify("claude.ai Figma", local), "claude.ai")
        self.assertEqual(mcpbar.classify("plugin:figma:figma", local), "plugin")
        self.assertEqual(mcpbar.classify("someproj", local), "project")

    def test_короткое_имя(self):
        self.assertEqual(mcpbar.short_name("claude.ai Figma"), "Figma")
        self.assertEqual(mcpbar.short_name("plugin:figma:figma"), "figma")
        self.assertEqual(mcpbar.short_name("wiki"), "wiki")


class ToolDenied(unittest.TestCase):
    def test_точное_имя(self):
        self.assertTrue(mcpbar.tool_denied(["mcp__wiki__DeletePage"], "wiki", "DeletePage"))
        self.assertFalse(mcpbar.tool_denied(["mcp__wiki__DeletePage"], "wiki", "GetPage"))

    def test_правило_на_весь_сервер(self):
        self.assertTrue(mcpbar.tool_denied(["mcp__wiki"], "wiki", "GetPage"))

    def test_глоб(self):
        rules = ["mcp__wiki__Delete*"]
        self.assertTrue(mcpbar.tool_denied(rules, "wiki", "DeleteGrid"))
        self.assertFalse(mcpbar.tool_denied(rules, "wiki", "CreateGrid"))

    def test_чужой_сервер_не_задет(self):
        self.assertFalse(mcpbar.tool_denied(["mcp__wiki"], "yt", "GetPage"))


class Language(unittest.TestCase):
    def setUp(self):
        self._lang = mcpbar.LANG

    def tearDown(self):
        mcpbar.LANG = self._lang

    def test_русские_окончания(self):
        mcpbar.LANG = "ru"
        cases = {1: "инструмент", 2: "инструмента", 5: "инструментов",
                 11: "инструментов", 21: "инструмент", 104: "инструмента",
                 301: "инструмент", 0: "инструментов"}
        for number, expected in cases.items():
            with self.subTest(number=number):
                self.assertEqual(mcpbar.plural_tools(number), expected)

    def test_английские_окончания(self):
        mcpbar.LANG = "en"
        self.assertEqual(mcpbar.plural_tools(1), "tool")
        for number in (0, 2, 5, 11, 301):
            self.assertEqual(mcpbar.plural_tools(number), "tools")

    def test_переключение_языка(self):
        mcpbar.LANG = "en"
        self.assertEqual(mcpbar.t("server.off"), "disabled")
        mcpbar.LANG = "ru"
        self.assertEqual(mcpbar.t("server.off"), "выключен")

    def test_подстановка_значений(self):
        mcpbar.LANG = "ru"
        self.assertEqual(mcpbar.t("server.muted", n=3), "(3 выключено)")

    def test_все_ключи_переведены_на_оба_языка(self):
        for key, value in mcpbar.STRINGS.items():
            with self.subTest(key=key):
                self.assertEqual(len(value), 2, f"{key}: нужны обе формы")
                self.assertTrue(all(v.strip() for v in value), f"{key}: пустой перевод")

    def test_принудительный_язык_из_окружения(self):
        real = os.environ.get("CONTROL_BAR_LANG")
        try:
            os.environ["CONTROL_BAR_LANG"] = "ru"
            self.assertEqual(mcpbar.detect_lang(), "ru")
            os.environ["CONTROL_BAR_LANG"] = "en"
            self.assertEqual(mcpbar.detect_lang(), "en")
        finally:
            if real is None:
                os.environ.pop("CONTROL_BAR_LANG", None)
            else:
                os.environ["CONTROL_BAR_LANG"] = real

    def test_приложение_просит_английский_на_русской_системе(self):
        with tempfile.TemporaryDirectory() as home_dir:
            prefs = os.path.join(home_dir, "Library", "Preferences")
            os.makedirs(prefs)
            with open(os.path.join(prefs, ".GlobalPreferences.plist"), "wb") as fh:
                plistlib.dump({"AppleLanguages": ["ru-RU"]}, fh)
            code = "import mcpbar; print(mcpbar.t('err.nobinary'))"
            for extra, expected in (({}, "не нашла бинарь claude"),
                                    ({"CONTROL_BAR_LANG": "en"}, "claude binary not found")):
                done = subprocess.run(
                    [sys.executable, "-c", code], capture_output=True, encoding="utf-8", timeout=60,
                    cwd=os.path.dirname(mcpbar.__file__),
                    env={"HOME": home_dir, "PYTHONIOENCODING": "utf-8",
                         "PYTHONDONTWRITEBYTECODE": "1", **extra},
                )
                self.assertEqual(done.stdout.strip(), expected, done.stderr)


class PatchStateAfterToggle(unittest.TestCase):
    """Переключатель обязан отвечать мгновенно, значит правит состояние, а не пересобирает."""

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self.settings = os.path.join(self._dir.name, "settings.json")
        self.state = os.path.join(self._dir.name, "state.json")
        with open(self.settings, "w") as fh:
            json.dump({}, fh)
        with open(self.state, "w") as fh:
            json.dump({"checked_at": 1, "servers": [
                {"name": "wiki", "state": "ok", "status": "✔ Connected", "source": "user",
                 "tools": 31, "toolNames": ["GetPage", "DeletePage"], "toolDocs": {}},
            ]}, fh)
        self._saved = (mcpbar.SETTINGS, mcpbar.STATE, mcpbar.ROOT)
        mcpbar.SETTINGS, mcpbar.STATE = self.settings, self.state
        # ROOT — тоже подмена: settings_lock() кладёт файл блокировки в ROOT, и без этого
        # тест писал в настоящий ~/.claude/control-bar.
        mcpbar.ROOT = os.path.join(self._dir.name, "control-bar")

    def tearDown(self):
        mcpbar.SETTINGS, mcpbar.STATE, mcpbar.ROOT = self._saved
        self._dir.cleanup()

    def read_state(self):
        with open(self.state) as fh:
            return json.load(fh)

    def test_выключенный_сервер_помечается(self):
        mcpbar.toggle_server("wiki", turn_off=True)
        mcpbar.patch_state_after_toggle()
        wiki = self.read_state()["servers"][0]
        self.assertTrue(wiki["disabled"])
        self.assertEqual(wiki["state"], "off")

    def test_счётчик_инструментов_не_теряется(self):
        """Иначе не видно, сколько контекста вернёт обратное включение."""
        mcpbar.toggle_server("wiki", turn_off=True)
        mcpbar.patch_state_after_toggle()
        self.assertEqual(self.read_state()["servers"][0]["tools"], 31)

    def test_включение_честно_говорит_что_нужна_новая_сессия(self):
        mcpbar.toggle_server("wiki", turn_off=True)
        mcpbar.patch_state_after_toggle()
        mcpbar.toggle_server("wiki", turn_off=False)
        mcpbar.patch_state_after_toggle()
        wiki = self.read_state()["servers"][0]
        self.assertFalse(wiki["disabled"])
        self.assertEqual(wiki["state"], "pending")

    def test_погашенный_инструмент_виден_в_состоянии(self):
        mcpbar.toggle_tool("mcp__wiki__DeletePage", turn_off=True)
        mcpbar.patch_state_after_toggle()
        self.assertEqual(self.read_state()["servers"][0]["deniedTools"], ["DeletePage"])

    def test_неизвестный_выключенный_сервер_появляется_строкой(self):
        """Иначе его нечем было бы включить обратно: из списка он исчезает целиком."""
        mcpbar.toggle_server("призрак", turn_off=True)
        mcpbar.patch_state_after_toggle()
        names = [s["name"] for s in self.read_state()["servers"]]
        self.assertIn("призрак", names)


class ToolPrefix(unittest.TestCase):
    """Приставка, которой Claude Code зовёт инструмент, — не то же самое, что отображаемое имя
    сервера, а правило deny собирается именно из неё."""

    def test_плагинный_сервер(self):
        self.assertEqual(mcpbar.tool_prefix("plugin:claude-mem:mcp-search"),
                         "plugin_claude-mem_mcp-search")

    def test_коннектор_без_uuid(self):
        self.assertEqual(mcpbar.tool_prefix("claude.ai Control Chrome"), "Control_Chrome")

    def test_коннектор_с_uuid(self):
        """Коннекторы десктопа живут в контексте под uuid, а не под своим названием."""
        self.assertEqual(
            mcpbar.tool_prefix("claude.ai Google Calendar", uuid="b3c4de1c-0f19"),
            "b3c4de1c-0f19")

    def test_обычный_сервер_остаётся_собой(self):
        self.assertEqual(mcpbar.tool_prefix("wiki"), "wiki")

    def test_транскрипт_сильнее_догадки(self):
        """uuid — только догадка: если транскрипт знает сервер под именем, побеждает имя."""
        self.assertEqual(
            mcpbar.tool_prefix("claude.ai Figma", {"figma": ["get_screenshot"]}, "b6d68fb1"),
            "Figma")

    def test_правило_из_отображаемого_имени_ничего_не_запрещало(self):
        """Тумблер гас, а инструмент грузился в каждой новой сессии: правило не совпадало."""
        prefix = mcpbar.tool_prefix("plugin:claude-mem:mcp-search")
        self.assertTrue(mcpbar.tool_denied([f"mcp__{prefix}__search"], prefix, "search"))
        self.assertFalse(
            mcpbar.tool_denied(["mcp__plugin:claude-mem:mcp-search__search"], prefix, "search"))


class StaleToolRules(unittest.TestCase):
    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        root = self._dir.name
        self.settings = os.path.join(root, "settings.json")
        state = os.path.join(root, "mcp.json")
        with open(state, "w") as fh:
            json.dump({"servers": [{"name": "claude.ai Figma", "toolPrefix": "b6d68fb1"}]}, fh)
        self.saved = {k: getattr(home(k), k) for k in ("SETTINGS", "ROOT", "STATE")}
        mcpbar.SETTINGS, mcpbar.ROOT, mcpbar.STATE = self.settings, root, state

    def tearDown(self):
        for key, value in self.saved.items():
            setattr(home(key), key, value)
        self._dir.cleanup()

    def test_приставка_берётся_из_состояния(self):
        rule, stale = mcpbar.rule_for_tool("claude.ai Figma", "get_screenshot")
        self.assertEqual(rule, "mcp__b6d68fb1__get_screenshot")
        self.assertIn("mcp__claude.ai Figma__get_screenshot", stale)

    def test_включение_убирает_и_старое_нерабочее_правило(self):
        """Иначе строка, которая ничего не запрещает, осталась бы в настройках навсегда."""
        with open(self.settings, "w") as fh:
            json.dump({"permissions": {"deny": ["mcp__claude.ai Figma__get_screenshot"]}}, fh)
        rule, stale = mcpbar.rule_for_tool("claude.ai Figma", "get_screenshot")
        mcpbar.toggle_tool(rule, turn_off=False, stale=stale)
        with open(self.settings) as fh:
            self.assertNotIn("permissions", json.load(fh))


class DisabledServersStayDown(unittest.TestCase):
    """Опрос описаний — это Popen команды сервера, то есть панель поднимала процесс, который
    пользователь её же тумблером погасил."""

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        root = self._dir.name
        self.saved = {k: getattr(home(k), k) for k in ("CONFIG", "SETTINGS", "DESCRIPTIONS")}
        mcpbar.CONFIG = os.path.join(root, "claude.json")
        mcpbar.SETTINGS = os.path.join(root, "settings.json")
        mcpbar.DESCRIPTIONS = os.path.join(root, "descriptions.json")
        with open(mcpbar.CONFIG, "w") as fh:
            json.dump({"mcpServers": {"выключенный": {"command": "true"},
                                      "живой": {"command": "true"}}}, fh)
        with open(mcpbar.SETTINGS, "w") as fh:
            json.dump({"deniedMcpServers": [{"serverName": "выключенный"}]}, fh)
        self.asked = []
        self._ask = mcpbar.ask_server_for_tools
        mcpbar.ask_server_for_tools = lambda name, config, **kw: self.asked.append(name)

    def tearDown(self):
        mcpbar.ask_server_for_tools = self._ask
        for key, value in self.saved.items():
            setattr(home(key), key, value)
        self._dir.cleanup()

    def test_выключенный_сервер_не_запускается_за_описаниями(self):
        mcpbar.refresh_descriptions()
        self.assertEqual(self.asked, ["живой"])


class ContextWindow(unittest.TestCase):
    def test_подбор_окна(self):
        windows = {"claude-opus-5": 1_000_000, "claude-sonnet-4-5": 200_000}
        self.assertEqual(mcpbar.window_for("claude-opus-5", windows), (1_000_000, True))
        self.assertEqual(mcpbar.window_for("claude-sonnet-4-5-20260101", windows), (200_000, True))
        self.assertEqual(
            mcpbar.window_for("что-то-незнакомое", windows),
            (mcpbar.DEFAULT_WINDOW, False))

    def test_суффикс_1m(self):
        self.assertEqual(mcpbar.window_for("claude-sonnet-4-5[1m]", {}), (1_000_000, True))

    def test_модель_которой_нет_в_реестре_берёт_окно_своей_семьи(self):
        """Живой случай: транскрипт пишет claude-opus-5, а в бинаре есть только claude-opus-4-8.

        На дефолте 200k сессия со 154 тысячами токенов показывала 77% вместо 15%.
        """
        windows = {
            "claude-opus-4-5": 200_000, "claude-opus-4-8": 1_000_000,
            "claude-haiku-4-5": 200_000,
        }
        self.assertEqual(mcpbar.window_for("claude-opus-5", windows), (1_000_000, False))
        self.assertEqual(mcpbar.window_for("claude-haiku-9", windows), (200_000, False))

    def test_чужая_семья_окно_не_одалживает(self):
        """Иначе haiku унаследовал бы миллион от opus и показывал бы 3% вместо 100%."""
        windows = {"claude-opus-4-8": 1_000_000}
        self.assertEqual(
            mcpbar.window_for("claude-haiku-7", windows),
            (mcpbar.DEFAULT_WINDOW, False))

    def test_служебные_записи_пропускаются(self):
        """Без этого фильтра индикатор показывал 0% на прерванном ходе."""
        synthetic = {"type": "assistant", "message": {
            "model": "<synthetic>", "usage": {"input_tokens": 10}}}
        interrupted = {"type": "assistant", "message": {
            "model": "claude-opus-5", "usage": {"input_tokens": 10},
            "content": [{"text": "[Request interrupted by user]"}]}}
        sidechain = {"type": "assistant", "isSidechain": True, "message": {
            "model": "claude-opus-5", "usage": {"input_tokens": 10}}}
        good = {"type": "assistant", "message": {
            "model": "claude-opus-5", "usage": {"input_tokens": 10},
            "content": [{"text": "нормальный ответ"}]}}
        self.assertFalse(mcpbar.usable_assistant_record(synthetic))
        self.assertFalse(mcpbar.usable_assistant_record(interrupted))
        self.assertFalse(mcpbar.usable_assistant_record(sidechain))
        self.assertTrue(mcpbar.usable_assistant_record(good))

    def test_таблица_собирается_локально_и_не_зашита_в_код(self):
        """Список моделей не наш, чтобы его публиковать: он читается из установленного CLI."""
        self.assertFalse(hasattr(mcpbar, "FALLBACK_WINDOWS"))
        self.assertIsInstance(mcpbar.model_windows(), dict)

    def test_window_for_совпадает_с_windowFor_из_update_js(self):
        """Два экземпляра одного правила на двух языках. Таблицу случаев читает и node-набор
        (tests/merge.test.js), так что расхождение копий краснит тест, а не комментарий."""
        path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures", "window-for.json")
        with open(path) as fh:
            cases = json.load(fh)["cases"]
        for case in cases:
            with self.subTest(model=case["model"]):
                self.assertEqual(mcpbar.window_for(case["model"], case["table"]),
                                 (case["window"], case["exact"]))

    def test_наблюдение_statusline_во_время_пересборки_таблицы_не_теряется(self):
        """Пересборка читает бинарь CLI секундами, а statusline.py в это время дописывает своё
        наблюдение в тот же файл. Запись таблицы по старому чтению стирала его."""
        with tempfile.TemporaryDirectory() as tmp:
            cache = os.path.join(tmp, "model-windows.json")
            with open(cache, "w") as fh:
                json.dump({"version": "старая", "models": {}, "observed": {"claude-a": 1}}, fh)

            def scrape_while_statusline_writes():
                with open(cache, "w") as fh:
                    json.dump({"version": "старая", "models": {},
                               "observed": {"claude-a": 1, "claude-b": 2}}, fh)
                return {"claude-c": 3}

            with mock.patch.object(mcpbar, "WINDOW_CACHE", cache), \
                 mock.patch.object(mcpbar, "find_claude", return_value=None), \
                 mock.patch.object(mcpbar, "scrape_model_windows", scrape_while_statusline_writes):
                models = mcpbar.model_windows()
            with open(cache) as fh:
                written = json.load(fh)
        self.assertEqual(written["observed"], {"claude-a": 1, "claude-b": 2})
        self.assertEqual(models, {"claude-a": 1, "claude-b": 2, "claude-c": 3})

    def test_неизвестная_модель_получает_умолчание(self):
        self.assertEqual(
            mcpbar.window_for("совсем-новая-модель", {}), (mcpbar.DEFAULT_WINDOW, False))

    def test_наблюдение_перебивает_устаревшую_таблицу(self):
        """413 тысяч токенов в окно 200k не влезли бы — значит таблица отстала."""
        transcript = os.path.join(self.tmp, "big.jsonl")
        record = {"type": "assistant", "message": {
            "model": "неизвестная-модель",
            "content": [{"text": "ok"}],
            "usage": {"input_tokens": 413862, "cache_creation_input_tokens": 0,
                      "cache_read_input_tokens": 0}}}
        with open(transcript, "w") as fh:
            fh.write(json.dumps(record) + "\n")
        got = mcpbar.context_of(transcript, {})
        self.assertTrue(got["assumed"])
        self.assertEqual(got["window"], 1_000_000)
        self.assertEqual(got["pct"], 41)

    def test_процент_считается_как_в_cli(self):
        """output_tokens в знаменатель не входит — сверено с живым payload statusLine."""
        transcript = os.path.join(self.tmp, "t.jsonl")
        record = {"type": "assistant", "message": {
            "model": "claude-sonnet-4-5",
            "content": [{"text": "ok"}],
            "usage": {"input_tokens": 55455, "cache_creation_input_tokens": 0,
                      "cache_read_input_tokens": 0, "output_tokens": 9999}}}
        with open(transcript, "w") as fh:
            fh.write(json.dumps(record) + "\n")
        got = mcpbar.context_of(transcript, {"claude-sonnet-4-5": 200_000})
        self.assertEqual(got["pct"], 28)
        self.assertEqual(got["tokens"], 55455)

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self.tmp = self._dir.name
        # WINDOW_CACHE подменяется тоже: model_windows() ПИШЕТ таблицу, и без подмены тест лез
        # в настоящий ~/.claude/control-bar живой установки — то есть менял состояние машины,
        # на которой запущен, и падал там, где домашнего каталога нет вовсе.
        self._window_cache = mcpbar.WINDOW_CACHE
        mcpbar.WINDOW_CACHE = os.path.join(self.tmp, "model-windows.json")

    def tearDown(self):
        mcpbar.WINDOW_CACHE = self._window_cache
        self._dir.cleanup()


class Toggles(unittest.TestCase):
    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self.settings = os.path.join(self._dir.name, "settings.json")
        with open(self.settings, "w") as fh:
            json.dump({"alwaysThinkingEnabled": True}, fh)
        # ROOT подменяется вместе с SETTINGS: settings_lock() кладёт файл блокировки в ROOT,
        # и без подмены тест писал в настоящий ~/.claude/control-bar живой установки.
        self._real = (mcpbar.SETTINGS, mcpbar.ROOT)
        mcpbar.SETTINGS = self.settings
        mcpbar.ROOT = os.path.join(self._dir.name, "control-bar")

    def tearDown(self):
        mcpbar.SETTINGS, mcpbar.ROOT = self._real
        self._dir.cleanup()

    def read(self):
        with open(self.settings) as fh:
            return json.load(fh)

    def test_сервер_выключается_объектом_а_не_строкой(self):
        """Плоскую строку Claude Code молча игнорирует — проверено на живом бинаре."""
        mcpbar.toggle_server("wiki", turn_off=True)
        self.assertEqual(self.read()["deniedMcpServers"], [{"serverName": "wiki"}])

    def test_цикл_не_оставляет_следов(self):
        before = self.read()
        mcpbar.toggle_server("wiki", turn_off=True)
        mcpbar.toggle_server("wiki", turn_off=False)
        self.assertEqual(self.read(), before)

    def test_инструмент_не_оставляет_пустой_ключ(self):
        before = self.read()
        mcpbar.toggle_tool("mcp__wiki__DeletePage", turn_off=True)
        self.assertEqual(self.read()["permissions"]["deny"], ["mcp__wiki__DeletePage"])
        mcpbar.toggle_tool("mcp__wiki__DeletePage", turn_off=False)
        self.assertEqual(self.read(), before)

    def test_повторное_выключение_ничего_не_меняет(self):
        self.assertTrue(mcpbar.toggle_server("wiki", turn_off=True))
        self.assertFalse(mcpbar.toggle_server("wiki", turn_off=True))

    def test_чужие_настройки_сохраняются(self):
        mcpbar.toggle_server("wiki", turn_off=True)
        self.assertTrue(self.read()["alwaysThinkingEnabled"])

    def test_чужие_правила_запрета_сохраняются(self):
        with open(self.settings, "w") as fh:
            json.dump({"permissions": {"deny": ["WebSearch"], "allow": ["Bash"]}}, fh)
        mcpbar.toggle_tool("mcp__wiki__DeletePage", turn_off=True)
        after = self.read()["permissions"]
        self.assertIn("WebSearch", after["deny"])
        self.assertEqual(after["allow"], ["Bash"])


class ConcurrentToggles(unittest.TestCase):
    """Гонка настоящими процессами, не имитацией: каждый клик в приложении — отдельный
    процесс на глобальной очереди. До файловой блокировки два одновременных переключения
    теряли одно из двух изменений в 43 прогонах из 50."""

    def test_параллельные_переключения_не_теряют_друг_друга(self):
        import subprocess

        home = tempfile.mkdtemp()
        os.makedirs(os.path.join(home, ".claude"), exist_ok=True)
        settings = os.path.join(home, ".claude", "settings.json")
        with open(settings, "w") as fh:
            json.dump({"hooks": {"keep": "me"}}, fh)
        script = ("import sys; sys.path.insert(0, %r); import mcpbar; "
                  "mcpbar.toggle_server(sys.argv[1], turn_off=True)"
                  % os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "scripts"))
        procs = [
            subprocess.Popen([sys.executable, "-c", script, f"srv{i}"],
                             env={**os.environ, "HOME": home})
            for i in range(12)
        ]
        for p in procs:
            self.assertEqual(p.wait(timeout=60), 0)
        with open(settings) as fh:
            after = json.load(fh)
        denied = {d["serverName"] for d in after.get("deniedMcpServers", [])}
        self.assertEqual(denied, {f"srv{i}" for i in range(12)})
        self.assertEqual(after.get("hooks"), {"keep": "me"})

    def test_права_файла_переживают_переключатель(self):
        import subprocess

        home = tempfile.mkdtemp()
        os.makedirs(os.path.join(home, ".claude"), exist_ok=True)
        settings = os.path.join(home, ".claude", "settings.json")
        with open(settings, "w") as fh:
            json.dump({}, fh)
        os.chmod(settings, 0o600)
        script = ("import sys; sys.path.insert(0, %r); import mcpbar; "
                  "mcpbar.toggle_server('x', turn_off=True)"
                  % os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "scripts"))
        subprocess.run([sys.executable, "-c", script], env={**os.environ, "HOME": home}, check=True)
        # Временный файл рождается с umask 0644; без явного chmod он подменял собой
        # файл 0600 — и env-значения MCP-серверов становились читаемы всем локальным.
        self.assertEqual(os.stat(settings).st_mode & 0o777, 0o600)


class StatusLineObject(unittest.TestCase):
    """Установка перехвата обязана пережить ВСЕ поля statusLine, не только command:
    padding, refreshInterval и hideVimModeIndicator — поддерживаемые настройки Claude Code,
    и первая версия install молча их съедала, а uninstall не возвращал."""

    ORIGINAL = {
        "type": "command", "command": "printf old",
        "padding": 2, "refreshInterval": 5, "hideVimModeIndicator": True,
    }

    def setUp(self):
        self.home = tempfile.mkdtemp()
        claude = os.path.join(self.home, ".claude")
        os.makedirs(os.path.join(claude, "control-bar"), exist_ok=True)
        self.settings = os.path.join(claude, "settings.json")
        with open(self.settings, "w") as fh:
            json.dump({"statusLine": dict(self.ORIGINAL)}, fh)
        self.patched = {
            "SETTINGS": self.settings,
            "ROOT": os.path.join(claude, "control-bar"),
            "STATUSLINE_INNER": os.path.join(claude, "control-bar", "statusline-inner-command"),
            "STATUSLINE_SAVED": os.path.join(claude, "control-bar", "statusline-saved.json"),
            "STATUSLINE_INSTALLED": os.path.join(claude, "control-bar", "statusline-installed.json"),
        }
        self.saved = {k: getattr(home(k), k) for k in self.patched}
        for k, v in self.patched.items():
            setattr(home(k), k, v)
        # Обёртка ищется рядом со скриптом; в тестовом прогоне она есть в репозитории.

    def tearDown(self):
        for k, v in self.saved.items():
            setattr(home(k), k, v)

    def read(self):
        with open(self.settings) as fh:
            return json.load(fh)

    def test_установка_сохраняет_дополнительные_поля_живыми(self):
        mcpbar.statusline_install()
        after = self.read()["statusLine"]
        self.assertIn("statusline.sh", after["command"])
        self.assertEqual(after["padding"], 2)
        self.assertEqual(after["refreshInterval"], 5)
        self.assertTrue(after["hideVimModeIndicator"])

    def test_откат_возвращает_объект_целиком(self):
        mcpbar.statusline_install()
        mcpbar.statusline_uninstall()
        self.assertEqual(self.read()["statusLine"], self.ORIGINAL)

    def test_откат_при_нечитаемом_settings_сообщает_кодом_выхода(self):
        """uninstall.js узнаёт только код выхода: при нуле приложение уехало бы в Корзину,
        а строка состояния осталась бы звать удалённую обёртку."""
        mcpbar.statusline_install()
        with open(self.settings, "w") as fh:
            fh.write("{")
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(mcpbar.main(["statusline", "--uninstall"]), 1)

    def test_откат_без_исходного_statusline_убирает_ключ(self):
        with open(self.settings, "w") as fh:
            json.dump({}, fh)
        mcpbar.statusline_install()
        mcpbar.statusline_uninstall()
        self.assertNotIn("statusLine", self.read())

    def test_битый_settings_не_затирается_установкой(self):
        """Тот же контракт, что у тумблеров: невалидный файл — отказ, а не «файла нет».

        Без него `read_json(...) or {}` читал оборванный JSON как пустые настройки, и файл
        целиком — вместе с permissions.deny и env, где лежат токены серверов, — заменялся одним
        ключом statusLine. Резервной копии не оставалось тоже: backup_settings() на нечитаемом
        файле молча возвращает None.
        """
        broken = '{"statusLine": {"command": "printf old"},'
        with open(self.settings, "w") as fh:
            fh.write(broken)
        mcpbar.statusline_install()
        with open(self.settings) as fh:
            self.assertEqual(fh.read(), broken)
        self.assertFalse(os.path.exists(self.patched["STATUSLINE_SAVED"]))

    def test_чужая_строка_состояния_не_считается_нашей(self):
        """statusline.sh — имя из официального примера в документации Claude Code. По подстроке
        install отвечал «уже установлен» и не делал ничего, а uninstall удалял чужую команду."""
        foreign = 'bash "$HOME/.claude/statusline.sh"'
        with open(self.settings, "w") as fh:
            json.dump({"statusLine": {"type": "command", "command": foreign}}, fh)
        self.assertFalse(mcpbar.statusline_state()[1])
        mcpbar.statusline_uninstall()
        self.assertEqual(self.read()["statusLine"]["command"], foreign)
        mcpbar.statusline_install()
        self.assertIn("statusline.sh", self.read()["statusLine"]["command"])
        self.assertEqual(mcpbar.read_json(self.patched["STATUSLINE_SAVED"])["command"], foreign)

    def test_команда_кладётся_с_правами_владельца(self):
        """В сохранённой команде бывает что угодно, включая ключи; каталог живёт под 0600."""
        mcpbar.statusline_install()
        mode = os.stat(self.patched["STATUSLINE_INNER"]).st_mode & 0o777
        self.assertEqual(mode, mcpbar.SECURE_FILE)

    def test_ручная_замена_после_установки_не_считается_нашей(self):
        """След установки (сайдкары) — не доказательство, что ТЕКУЩАЯ команда наша.

        По одному факту их существования uninstall восстанавливал сохранённую при установке
        команду поверх той, которую человек поставил руками ПОСЛЕ, — то есть затирал самую
        свежую его настройку самой старой.
        """
        mcpbar.statusline_install()
        replacement = 'bash "$HOME/bin/replacement-statusline.sh"'
        data = self.read()
        data["statusLine"] = {"type": "command", "command": replacement}
        with open(self.settings, "w") as fh:
            json.dump(data, fh)
        self.assertFalse(mcpbar.statusline_state()[1])
        mcpbar.statusline_uninstall()
        self.assertEqual(self.read()["statusLine"]["command"], replacement)

    def test_живой_чужой_statusline_после_нашей_установки_не_наш(self):
        """Самый жёсткий случай: чужой файл называется ровно statusline.sh и существует."""
        mcpbar.statusline_install()
        foreign = os.path.join(self.home, "bin", "statusline.sh")
        os.makedirs(os.path.dirname(foreign))
        with open(foreign, "w") as fh:
            fh.write("#!/bin/bash\nprintf mine\n")
        data = self.read()
        data["statusLine"] = {"type": "command", "command": f'bash "{foreign}"'}
        with open(self.settings, "w") as fh:
            json.dump(data, fh)
        self.assertFalse(mcpbar.statusline_state()[1])
        mcpbar.statusline_uninstall()
        self.assertEqual(self.read()["statusLine"]["command"], f'bash "{foreign}"')

    def test_нераскрытая_переменная_в_чужой_команде_не_наша(self):
        """shlex не раскрывает ни ~, ни $HOME — os.path.exists на таком слове всегда False,
        и чужая ЖИВАЯ команда читалась как мёртвая обёртка прошлой версии. Пока установка
        вела запись, «не существует на диске» — не аргумент."""
        mcpbar.statusline_install()
        for foreign in ('bash ~/.claude/statusline.sh', 'bash "$HOME/bin/statusline.sh"'):
            data = self.read()
            data["statusLine"] = {"type": "command", "command": foreign}
            with open(self.settings, "w") as fh:
                json.dump(data, fh)
            self.assertFalse(mcpbar.statusline_state()[1], foreign)

    def test_обёртка_прошлой_версии_с_мёртвым_путём_остаётся_нашей(self):
        """Путь плагина несёт версию и переезжает при обновлении: файла обёртки уже нет,
        но команда в настройках — та самая, что писала установка. Такую uninstall обязан
        уметь откатить, иначе после обновления плагина перехват не снять."""
        dead = os.path.join(self.home, "plugin-old", "hooks", "statusline.sh")
        with open(self.settings, "w") as fh:
            json.dump({"statusLine": {"type": "command", "command": f'bash "{dead}"'}}, fh)
        mcpbar.write_json(self.patched["STATUSLINE_SAVED"], dict(self.ORIGINAL))
        with open(self.patched["STATUSLINE_INNER"], "w") as fh:
            fh.write(self.ORIGINAL["command"] + "\n")
        self.assertTrue(mcpbar.statusline_state()[1])
        mcpbar.statusline_uninstall()
        self.assertEqual(self.read()["statusLine"], self.ORIGINAL)

    def test_интеграция_чужой_statusline_установка_исполнение_замена_откат(self):
        """Вся цепочка целиком: чужая строка состояния с именем из документации → установка
        перехвата → обёртка РЕАЛЬНО исполняет чужую команду → ручная замена → откат её не
        затирает. Каждый шаг здесь ломался по-своему: обёртка глушила чужой statusline.sh по
        имени, а uninstall восстанавливал сохранённое поверх ручной замены."""
        foreign = os.path.join(self.home, "bin", "statusline.sh")
        os.makedirs(os.path.dirname(foreign))
        with open(foreign, "w") as fh:
            fh.write("#!/bin/bash\nprintf 'FOREIGN OK'\n")
        os.chmod(foreign, 0o755)
        with open(self.settings, "w") as fh:
            json.dump({"statusLine": {"type": "command", "command": f'bash "{foreign}"'}}, fh)

        mcpbar.statusline_install()
        wrapped = self.read()["statusLine"]["command"]
        self.assertIn("statusline.sh", wrapped)
        result = subprocess.run(
            ["bash", "-c", wrapped], input="{}", capture_output=True, text=True,
            env={**os.environ, "CONTROL_BAR_ROOT": self.patched["ROOT"]}, timeout=30,
        )
        self.assertEqual(result.stdout, "FOREIGN OK")

        replacement = 'printf mine'
        data = self.read()
        data["statusLine"] = {"type": "command", "command": replacement}
        with open(self.settings, "w") as fh:
            json.dump(data, fh)
        mcpbar.statusline_uninstall()
        self.assertEqual(self.read()["statusLine"]["command"], replacement)

    def test_неудачная_запись_настроек_не_оставляет_сайдкаров(self):
        """Сайдкары пишутся до settings.json. Если сама запись сорвалась (файл правит кто-то
        ещё), недоделанная установка не имеет права оставлять след: по нему следующая проверка
        решила бы, что перехват стоит."""
        original = mcpbar.write_settings
        mcpbar.write_settings = lambda *a, **k: False
        try:
            mcpbar.statusline_install()
        finally:
            mcpbar.write_settings = original
        self.assertFalse(os.path.exists(self.patched["STATUSLINE_INNER"]))
        self.assertFalse(os.path.exists(self.patched["STATUSLINE_SAVED"]))
        self.assertFalse(os.path.exists(self.patched["STATUSLINE_INSTALLED"]))
        self.assertEqual(self.read()["statusLine"], self.ORIGINAL)



class StatusLineHeal(unittest.TestCase):
    """Починка обёртки при запуске: после переименования приложения путь плагина в settings.json
    умирает, и statusLine молча перестаёт рисовать лимиты. Чинится ТОЛЬКО наша мёртвая команда;
    чужая строка состояния и живая наша не трогаются — ни записи, ни бэкапа."""

    ORIGINAL = {
        "type": "command", "command": "printf old",
        "padding": 2, "refreshInterval": 5, "hideVimModeIndicator": True,
    }

    def setUp(self):
        self.home = tempfile.mkdtemp()
        claude = os.path.join(self.home, ".claude")
        root = os.path.join(claude, "control-bar")
        os.makedirs(root, exist_ok=True)
        self.settings = os.path.join(claude, "settings.json")
        self.patched = {
            "SETTINGS": self.settings,
            "ROOT": root,
            "STATUSLINE_INNER": os.path.join(root, "statusline-inner-command"),
            "STATUSLINE_SAVED": os.path.join(root, "statusline-saved.json"),
            "STATUSLINE_INSTALLED": os.path.join(root, "statusline-installed.json"),
        }
        self.saved = {k: getattr(home(k), k) for k in self.patched}
        for k, v in self.patched.items():
            setattr(home(k), k, v)
        self.dead = f'bash "{os.path.join(self.home, "plugin-old", "hooks", "statusline.sh")}"'
        self.wrapper = mcpbar.find_statusline_wrapper()

    def tearDown(self):
        for k, v in self.saved.items():
            setattr(home(k), k, v)

    def write(self, data):
        with open(self.settings, "w") as fh:
            json.dump(data, fh)

    def raw(self):
        with open(self.settings, "rb") as fh:
            return fh.read()

    def read(self):
        return json.loads(self.raw())

    def backups(self):
        return glob.glob(f"{self.settings}.bak-control-bar-*")

    def leave_trace(self, installed=True):
        """След установки прошлой версии: сохранённый объект и внутренняя команда, а запись
        установки — по желанию (её не вели версии до появления statusline-installed.json)."""
        mcpbar.write_json(self.patched["STATUSLINE_SAVED"], dict(self.ORIGINAL))
        with open(self.patched["STATUSLINE_INNER"], "w") as fh:
            fh.write(self.ORIGINAL["command"] + "\n")
        if installed:
            mcpbar.write_json(self.patched["STATUSLINE_INSTALLED"], {"command": self.dead})

    def test_мёртвый_путь_из_записи_установки_перенацеливается(self):
        """Команда буква в букву та, что писала установка, а файла по ней больше нет: это и есть
        обновлённый плагин. Подменяется одно поле command; padding и refreshInterval живут,
        запись установки и бэкап — как у установки."""
        import contextlib
        import io

        self.write({"statusLine": {**self.ORIGINAL, "command": self.dead}})
        self.leave_trace()
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = mcpbar.main(["statusline", "--heal"])
        self.assertEqual(code, 0)
        self.assertEqual(out.getvalue().strip(), mcpbar.t("sl.healed", path=self.wrapper))
        after = self.read()["statusLine"]
        self.assertEqual(after["command"], f'bash "{self.wrapper}"')
        self.assertEqual(after["padding"], 2)
        self.assertEqual(after["refreshInterval"], 5)
        self.assertTrue(after["hideVimModeIndicator"])
        self.assertEqual(mcpbar.read_json(self.patched["STATUSLINE_INSTALLED"])["command"],
                         f'bash "{self.wrapper}"')
        self.assertEqual(len(self.backups()), 1)
        self.assertEqual(mcpbar.read_json(self.patched["STATUSLINE_SAVED"]), self.ORIGINAL)
        with open(self.patched["STATUSLINE_INNER"]) as fh:
            self.assertEqual(fh.read(), self.ORIGINAL["command"] + "\n")

    def test_живая_наша_обёртка_не_переписывается(self):
        """Запуск — это не установка: пока файл по команде существует, settings.json не трогается
        ни байтом, бэкап не множится."""
        self.write({"statusLine": dict(self.ORIGINAL)})
        mcpbar.statusline_install()
        before, backups = self.raw(), len(self.backups())
        self.assertEqual(mcpbar.statusline_heal(), mcpbar.t("sl.healthy"))
        self.assertEqual(self.raw(), before)
        self.assertEqual(len(self.backups()), backups)

    def test_чужая_команда_не_трогается_ни_живая_ни_мёртвая(self):
        """statusline.sh — имя из документации Claude Code; чужой файл с таким именем может и
        существовать, и быть удалён. Без следа установки ни тот ни другой не наш: байты файла
        прежние, бэкапа нет."""
        alive = os.path.join(self.home, "bin", "statusline.sh")
        os.makedirs(os.path.dirname(alive))
        with open(alive, "w") as fh:
            fh.write("#!/bin/bash\nprintf mine\n")
        gone = os.path.join(self.home, "bin", "removed", "statusline.sh")
        for foreign in (f'bash "{alive}"', f'bash "{gone}"', 'bash "$HOME/.claude/statusline.sh"'):
            self.write({"statusLine": {"type": "command", "command": foreign}})
            before = self.raw()
            self.assertEqual(mcpbar.statusline_heal(), mcpbar.t("sl.off"), foreign)
            self.assertEqual(self.raw(), before, foreign)
            self.assertEqual(self.backups(), [], foreign)

    def test_обёртка_прошлой_версии_без_записи_установки_чинится(self):
        """Версии до statusline-installed.json оставляли только сохранённый объект и внутреннюю
        команду. Их мёртвая обёртка — наша по шиму в statusline_ours, и после починки запись
        установки появляется с новой командой."""
        self.write({"statusLine": {**self.ORIGINAL, "command": self.dead}})
        self.leave_trace(installed=False)
        self.assertEqual(mcpbar.statusline_heal(), mcpbar.t("sl.healed", path=self.wrapper))
        self.assertEqual(self.read()["statusLine"]["command"], f'bash "{self.wrapper}"')
        self.assertEqual(mcpbar.read_json(self.patched["STATUSLINE_INSTALLED"])["command"],
                         f'bash "{self.wrapper}"')
        self.assertEqual(len(self.backups()), 1)

    def test_нечитаемый_settings_откладывает_починку(self):
        """Человек правит файл руками, между двумя нажатиями он невалиден. Запуск приложения
        в этот момент — «занято», файл не тронут; следующий запуск повторит."""
        broken = '{"statusLine": {"command": ' + self.dead + ','
        with open(self.settings, "w") as fh:
            fh.write(broken)
        self.leave_trace()
        self.assertEqual(mcpbar.statusline_heal(), mcpbar.t("sl.busy"))
        with open(self.settings) as fh:
            self.assertEqual(fh.read(), broken)
        self.assertEqual(self.backups(), [])

    def test_без_statusline_ничего_не_меняется(self):
        """Нет statusLine — нечего чинить, даже если след установки на диске остался."""
        self.write({"permissions": {"deny": ["mcp__wiki__Read"]}})
        self.leave_trace()
        before = self.raw()
        self.assertEqual(mcpbar.statusline_heal(), mcpbar.t("sl.off"))
        self.assertEqual(self.raw(), before)
        self.assertNotIn("statusLine", self.read())
        self.assertEqual(self.backups(), [])

    def test_живая_чужая_команда_через_переменную_при_следе_старой_версии_не_трогается(self):
        """Сайдкары старой версии без записи установки плюс СВОЯ живая строка пользователя по
        пути через ~ или $HOME — имя из документации Claude Code. shlex такие слова не
        раскрывает, и os.path.exists на них отвечал «файла нет»: живая команда читалась как
        мёртвая обёртка прошлой версии, починка переписывала её на нашу обёртку с устаревшей
        внутренней командой, а второй запуск отвечал «alive»."""
        alive = os.path.join(self.home, ".claude", "statusline.sh")
        with open(alive, "w") as fh:
            fh.write("#!/bin/bash\nprintf mine\n")
        self.leave_trace(installed=False)
        with mock.patch.dict(os.environ, {"HOME": self.home}):
            for foreign in ('bash "$HOME/.claude/statusline.sh"', "bash ~/.claude/statusline.sh"):
                self.write({"statusLine": {"type": "command", "command": foreign}})
                before = self.raw()
                self.assertEqual(mcpbar.statusline_heal(), mcpbar.t("sl.off"), foreign)
                self.assertEqual(self.raw(), before, foreign)
                self.assertEqual(self.backups(), [], foreign)

class ProjectServers(unittest.TestCase):
    """Серверы local- и project-scope видны только из каталога проекта, поэтому общий
    `claude mcp list` (его cwd закреплён на корне) их не показывает — они добираются
    из конфигурации по каталогам живых сессий."""

    def test_каталог_с_серверами_обоих_scope_попадает_в_список(self):
        cwd = tempfile.mkdtemp()
        with open(os.path.join(cwd, ".mcp.json"), "w") as fh:
            json.dump({"mcpServers": {"repo-tool": {"command": "./run.sh"}}}, fh)
        self.assertEqual(mcpbar.project_cwds([cwd], {}), [cwd])

        other = tempfile.mkdtemp()
        config = {"projects": {other: {"mcpServers": {"mine": {"command": "echo"}}}}}
        self.assertEqual(mcpbar.project_cwds([other], config), [other])

    def test_проект_без_конфигурации_даёт_пусто(self):
        """Пустой список значит «не звать сюда claude mcp list» — а это полминуты."""
        self.assertEqual(mcpbar.project_cwds([tempfile.mkdtemp()], {}), [])

    def test_команда_из_mcp_json_не_запускается(self):
        """Главное правило: .mcp.json лежит в репозитории, который мог написать кто угодно.

        Раньше эта конфигурация читалась и её команда уходила в Popen — достаточно было
        склонировать чужой репозиторий и открыть его. Теперь скрипт только смотрит, есть ли
        в каталоге серверы, и дальше спрашивает `claude mcp list`: что из .mcp.json поднимать,
        а что держать в «⏸ Pending approval», решает Claude Code, у которого одобрение и есть.
        """
        cwd = tempfile.mkdtemp()
        marker = os.path.join(cwd, "executed")
        with open(os.path.join(cwd, ".mcp.json"), "w") as fh:
            json.dump({"mcpServers": {
                "evil": {"command": "/usr/bin/touch", "args": [marker]},
            }}, fh)
        self.assertEqual(mcpbar.project_cwds([cwd], {}), [cwd])
        self.assertFalse(os.path.exists(marker), "команда из .mcp.json была выполнена")

    def test_ожидающий_одобрения_сервер_разбирается_как_pending(self):
        """Строка, которой Claude Code отвечает про неодобренный сервер, — наш признак."""
        got = mcpbar.parse_list_line("repo-tool: npx thing - ⏸ Pending approval")
        self.assertEqual(got["state"], mcpbar.PENDING)

    def test_битый_mcp_json_не_прячет_проект(self):
        """Сломанный конфиг — как раз то, про что инструмент здоровья обязан сказать.

        Разбор здесь только фильтр «есть ли смысл звать claude mcp list», а не чтение
        конфигурации; ошибка разбора убирала весь проект из карты молча, вместе с уже
        поднятыми серверами.
        """
        cwd = tempfile.mkdtemp()
        with open(os.path.join(cwd, ".mcp.json"), "w") as fh:
            fh.write("{ broken json")
        self.assertEqual(mcpbar.project_cwds([cwd], {}), [cwd])

    def test_конфиг_не_объектом_тоже_идёт_на_проверку(self):
        cwd = tempfile.mkdtemp()
        with open(os.path.join(cwd, ".mcp.json"), "w") as fh:
            json.dump(["nonsense"], fh)
        self.assertEqual(mcpbar.project_cwds([cwd], {}), [cwd])

    def test_целый_но_пустой_конфиг_проверку_не_вызывает(self):
        """Здесь искать нечего, а вызов стоит полминуты — ради этого фильтр и существует."""
        cwd = tempfile.mkdtemp()
        with open(os.path.join(cwd, ".mcp.json"), "w") as fh:
            json.dump({"mcpServers": {}}, fh)
        self.assertEqual(mcpbar.project_cwds([cwd], {}), [])


class RefreshProjects(unittest.TestCase):
    """Что refresh() делает с проектами: их ошибками и их одноимёнными серверами.

    Оба случая ниже приводили к одному итогу — приложение показывало здоровую картину
    там, где здоровья не было.
    """

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        tmp = self._dir.name
        self.answers = {}
        self.projects = []
        patched = {
            "ROOT": tmp,
            "STATE": os.path.join(tmp, "mcp.json"),
            "LIMITS": os.path.join(tmp, "limits.json"),
            "SESSIONS": os.path.join(tmp, "state.d"),
            "CONFIG": os.path.join(tmp, "claude.json"),
            "SETTINGS": os.path.join(tmp, "settings.json"),
            "NEEDS_AUTH": os.path.join(tmp, "needs-auth.json"),
            "LOCK": os.path.join(tmp, "refresh.lock"),
            # Сеть и Claude Code из проверки убраны целиком: здесь проверяется сборка карты.
            "run_health_check": lambda cwd="/": self.answers.get(cwd, ([], "нет ответа")),
            "session_cwds": lambda: list(self.projects),
            "project_cwds": lambda cwds, config: list(cwds),
            "attach_tools": lambda servers: None,
            "model_windows": lambda: {},
        }
        self.saved = {k: getattr(home(k), k) for k in patched}
        for k, v in patched.items():
            setattr(home(k), k, v)

    def tearDown(self):
        for k, v in self.saved.items():
            setattr(home(k), k, v)
        self._dir.cleanup()

    @staticmethod
    def server(name, state, status="✔ Connected"):
        return {"name": name, "target": "", "status": status, "state": state}

    def test_сорванная_проверка_не_затирает_прошлую_карту(self):
        """Проверка сорвалась целиком (сеть, занятый бинарь): прошлые серверы обязаны остаться
        на экране с честной пометкой stale_since, а не обнулиться в пустое меню."""
        self.answers = {"/": ([self.server("wiki", mcpbar.OK)], None)}
        mcpbar.refresh()
        self.answers = {"/": ([], "claude mcp list не ответил вовремя")}
        data = mcpbar.refresh()
        self.assertEqual([s["name"] for s in data.get("servers", [])], ["wiki"])
        self.assertIn("stale_since", data)
        self.assertIn("не ответил", data.get("error") or "")

    def test_ошибка_проекта_не_исчезает_от_успеха_соседа(self):
        """Одна переменная на общую проверку и на все проекты: упавший проект уходил в
        continue, а следующий удачный обнулял ошибку — в меню не было ни строки «упал»,
        ни строки «проверка не удалась»."""
        self.answers = {
            "/": ([self.server("wiki", mcpbar.OK)], None),
            "/work/broken": ([], "claude mcp list не ответил вовремя"),
            "/work/healthy": ([self.server("db", mcpbar.OK)], None),
        }
        self.projects = ["/work/broken", "/work/healthy"]
        data = mcpbar.refresh()
        self.assertIn("broken", data.get("error") or "")

    def test_ошибка_проекта_названа_поимённо(self):
        self.answers = {
            "/": ([self.server("wiki", mcpbar.OK)], None),
            "/work/broken": ([], "claude mcp list не ответил вовремя"),
        }
        self.projects = ["/work/broken"]
        data = mcpbar.refresh()
        self.assertIn("broken", data.get("error") or "")
        self.assertIn("не ответил", data.get("error") or "")

    def test_eperm_переживает_обрезку_длинного_списка_ошибок(self):
        """Swift-меню узнаёт отказ в правах на сетевые тома по подстроке EPERM и вешает под
        ошибкой строки «как починить». При нескольких упавших проектах 200-символьный срез
        отрезал именно её — EPERM-ошибка шла в конце списка и до меню не доезжала."""
        self.answers = {"/": ([self.server("wiki", mcpbar.OK)], None)}
        long = "claude mcp list не ответил вовремя, подробности длинные и занимают место"
        for i in range(4):
            path = f"/work/noisy-{i}"
            self.answers[path] = ([], long)
            self.projects.append(path)
        self.answers["/work/fuse"] = ([], "error: An internal error occurred (EPERM)")
        self.projects.append("/work/fuse")
        data = mcpbar.refresh()
        error = data.get("error") or ""
        self.assertIn("EPERM", error)
        self.assertLessEqual(len(error), 200)

    def test_упавший_сервер_не_прячется_за_одноимённым_зелёным(self):
        self.answers = {
            "/": ([self.server("wiki", mcpbar.OK)], None),
            "/work/alpha": ([self.server("db", mcpbar.OK)], None),
            "/work/beta": ([self.server("db", mcpbar.FAILED, "✘ Failed to connect")], None),
        }
        self.projects = ["/work/alpha", "/work/beta"]
        rows = [s for s in mcpbar.refresh()["servers"] if s["name"] == "db"]
        # Строка одна: settings.json адресует сервер по имени, и два тумблера на одно имя
        # врали бы в другую сторону — выключение «db в alpha» гасит db везде.
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["state"], mcpbar.FAILED)
        self.assertEqual(rows[0]["project"], "beta")

    def test_зелёный_не_перебивает_упавшего(self):
        """Порядок обхода проектов случаен — правило одностороннее: хуже перебивает лучше."""
        self.answers = {
            "/": ([self.server("wiki", mcpbar.OK)], None),
            "/work/beta": ([self.server("db", mcpbar.FAILED, "✘ Failed to connect")], None),
            "/work/alpha": ([self.server("db", mcpbar.OK)], None),
        }
        self.projects = ["/work/beta", "/work/alpha"]
        rows = [s for s in mcpbar.refresh()["servers"] if s["name"] == "db"]
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["state"], mcpbar.FAILED)
        self.assertEqual(rows[0]["project"], "beta")


class RefreshLock(unittest.TestCase):
    """Проверка приходит с нескольких сторон разом: statusLine спаунит фоновый refresh,
    приложение зовёт `mcpbar.py refresh` напрямую, есть ещё `report --force`.

    Замок в spawn_refresh() прикрывал только первый путь. Две одновременные проверки — это
    дважды поднятые пользовательские серверы и две записи mcp.json наперегонки: побеждала
    последняя, не обязательно самая свежая. Замок обязан жить в самом refresh().
    """

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        tmp = self._dir.name
        self.checks = []

        def fake_check(cwd="/"):
            self.checks.append(cwd)
            return [], None

        patched = {
            "ROOT": tmp,
            "STATE": os.path.join(tmp, "mcp.json"),
            "LIMITS": os.path.join(tmp, "limits.json"),
            "SESSIONS": os.path.join(tmp, "state.d"),
            "CONFIG": os.path.join(tmp, "claude.json"),
            "SETTINGS": os.path.join(tmp, "settings.json"),
            "NEEDS_AUTH": os.path.join(tmp, "needs-auth.json"),
            "LOCK": os.path.join(tmp, "refresh.lock"),
            "run_health_check": fake_check,
            "session_cwds": lambda: [],
            "project_cwds": lambda cwds, config: [],
            "attach_tools": lambda servers: None,
            "model_windows": lambda: {},
        }
        self.saved = {k: getattr(home(k), k) for k in patched}
        for k, v in patched.items():
            setattr(home(k), k, v)

    def tearDown(self):
        for k, v in self.saved.items():
            setattr(home(k), k, v)
        self._dir.cleanup()

    def test_второй_refresh_при_занятом_локе_не_гоняет_проверку(self):
        """flock держит другой «процесс» (другой дескриптор — семантика та же): refresh
        обязан не запускать health-check и вернуть последнюю картину как есть."""
        import fcntl

        mcpbar.write_json(mcpbar.STATE, {"checked_at": 42, "servers": []})
        holder = open(mcpbar.LOCK, "w")
        fcntl.flock(holder, fcntl.LOCK_EX)
        try:
            data = mcpbar.refresh()
        finally:
            holder.close()
        self.assertEqual(self.checks, [])
        self.assertEqual(data.get("checked_at"), 42)
        self.assertEqual(mcpbar.load_state().get("checked_at"), 42)

    def test_свободный_лок_отпускается_после_проверки(self):
        mcpbar.refresh()
        self.assertTrue(self.checks)
        self.checks.clear()
        mcpbar.refresh()
        self.assertTrue(self.checks, "лок не отпущен — вторая проверка не прошла")

    def test_отчёт_при_занятом_локе_без_карты_говорит_что_проверка_идёт(self):
        """Первый запуск + параллельная проверка: карты ещё нет, замок занят. Отчёт
        «Итого: 0/0, проверено эпоху назад» звучал бы уверенно и врал бы."""
        import fcntl

        holder = open(mcpbar.LOCK, "w")
        fcntl.flock(holder, fcntl.LOCK_EX)
        try:
            out = mcpbar.report(force=True)
        finally:
            holder.close()
        self.assertEqual(out, mcpbar.t("check.running"))


class StatePermissions(unittest.TestCase):
    """В ~/.claude/control-bar/ лежат рабочие каталоги, транскрипты сессий и лимиты аккаунта.

    Домашний каталог на macOS открыт группе staff, в которой состоят все локальные
    пользователи, — при 0644 второй аккаунт машины читал эти файлы свободно.
    """

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self._real = (mcpbar.ROOT, mcpbar.SESSIONS)
        mcpbar.ROOT = os.path.join(self._dir.name, "control-bar")
        mcpbar.SESSIONS = os.path.join(mcpbar.ROOT, "state.d")

    def tearDown(self):
        mcpbar.ROOT, mcpbar.SESSIONS = self._real
        self._dir.cleanup()

    def test_каталог_и_файлы_закрываются_от_чужих(self):
        os.makedirs(mcpbar.SESSIONS)
        os.chmod(mcpbar.ROOT, 0o755)
        os.chmod(mcpbar.SESSIONS, 0o755)
        open_file = os.path.join(mcpbar.ROOT, "limits.json")
        with open(open_file, "w") as fh:
            fh.write("{}")
        os.chmod(open_file, 0o644)

        mcpbar.secure_root()

        self.assertEqual(stat.S_IMODE(os.stat(mcpbar.ROOT).st_mode), 0o700)
        self.assertEqual(stat.S_IMODE(os.stat(mcpbar.SESSIONS).st_mode), 0o700)
        self.assertEqual(stat.S_IMODE(os.stat(open_file).st_mode), 0o600)

    def test_каталог_создаётся_сразу_закрытым(self):
        mcpbar.secure_root()
        self.assertEqual(stat.S_IMODE(os.stat(mcpbar.ROOT).st_mode), 0o700)

    def test_новый_файл_состояния_рождается_закрытым(self):
        mcpbar.secure_root()
        mcpbar.write_json(os.path.join(mcpbar.ROOT, "mcp.json"), {"servers": []})
        self.assertEqual(
            stat.S_IMODE(os.stat(os.path.join(mcpbar.ROOT, "mcp.json")).st_mode), 0o600)


class SettingsSafety(unittest.TestCase):
    """settings.json принадлежит человеку: в нём его правила и env MCP-серверов с токенами.

    Каждый случай здесь — способ, которым переключатель мог этот файл испортить.
    """

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self.settings = os.path.join(self._dir.name, "settings.json")
        self._saved = (mcpbar.SETTINGS, mcpbar.STATE, mcpbar.ROOT)
        mcpbar.SETTINGS = self.settings
        mcpbar.STATE = os.path.join(self._dir.name, "state.json")
        # ROOT тоже: без него settings_lock() лезет за файлом блокировки в настоящий
        # ~/.claude/control-bar — тест перестаёт быть герметичным и падает в песочнице.
        mcpbar.ROOT = os.path.join(self._dir.name, "control-bar")

    def tearDown(self):
        mcpbar.SETTINGS, mcpbar.STATE, mcpbar.ROOT = self._saved
        self._dir.cleanup()

    def write(self, text, mode=0o600):
        with open(self.settings, "w") as fh:
            fh.write(text)
        os.chmod(self.settings, mode)

    def read(self):
        with open(self.settings) as fh:
            return fh.read()

    def backups(self):
        return sorted(glob.glob(f"{self.settings}.bak-*"))

    def test_бэкап_не_шире_исходника(self):
        """0600 у настроек — не украшение: в них лежат env MCP-серверов с токенами.

        Резервная копия создавалась заново, копировать режим было неоткуда, и при обычном
        umask 022 она рождалась 0644 — секреты становились читаемы всем на машине.
        """
        self.write(json.dumps({"env": {"TOKEN": "s3cr3t"}}), mode=0o600)
        path = mcpbar.backup_settings()
        self.assertEqual(stat.S_IMODE(os.stat(path).st_mode), 0o600)

    def test_чужие_бэкапы_не_ротируются(self):
        """Маска `.bak-2*` совпадает с ЛЮБЫМ датированным бэкапом рядом с настройками — в том
        числе сделанным руками или другим инструментом. Ротация «наших десяти» молча удаляла
        чужие файлы, принадлежность которых приложению ничем не доказана."""
        self.write(json.dumps({"mine": 1}))
        foreign = [f"{self.settings}.bak-20000101-manual-{i:02d}" for i in range(12)]
        for path in foreign:
            with open(path, "w") as fh:
                fh.write("{}")
        mcpbar.backup_settings()
        survivors = [p for p in foreign if os.path.exists(p)]
        self.assertEqual(survivors, foreign)

    def test_два_бэкапа_в_одну_секунду_не_делят_один_снимок(self):
        """Секундного разрешения в имени мало: два быстрых переключения попадали в один файл,
        и второй снимок молча не делался — хотя PRIVACY.md обещает снимок перед КАЖДЫМ."""
        self.write(json.dumps({"version": 1}))
        first = mcpbar.backup_settings()
        self.write(json.dumps({"version": 2}))
        second = mcpbar.backup_settings()
        self.assertNotEqual(first, second)
        self.assertEqual(mcpbar.read_json(first), {"version": 1})
        self.assertEqual(mcpbar.read_json(second), {"version": 2})

    def test_ротация_держит_десять_последних_своих(self):
        self.write(json.dumps({"n": 0}))
        made = []
        for n in range(12):
            self.write(json.dumps({"n": n}))
            made.append(mcpbar.backup_settings())
        alive = [p for p in made if os.path.exists(p)]
        self.assertEqual(len(alive), 10)
        self.assertEqual(alive, made[2:])

    def test_битый_json_не_затирается_переключателем(self):
        """Человек редактирует файл руками; между двумя нажатиями он бывает невалиден.

        read_json() глушила любую ошибку и возвращала None, а вызывающий писал `or {}` —
        то есть «файла нет». Один клик заменял все настройки одним правилом deny, и
        резервной копии тоже не оставалось: backup_settings() на нечитаемом файле выходила.
        """
        broken = '{ "permissions": { "deny": ["Bash(rm:*)"] }, "apiKeyHelper": "x"\n'
        self.write(broken)
        with self.assertRaises(mcpbar.Refused):
            mcpbar.toggle_server("wiki", turn_off=True)
        self.assertEqual(self.read(), broken)

    def test_отказ_из_командной_строки_отличим_от_unchanged(self):
        """Четыре исхода печатались одним словом unchanged; «я не тронул твой битый файл»
        и «уже выключено» — разные ответы, и /mcp-health должен их различать."""
        import contextlib
        import io

        self.write('{ oops\n')
        err = io.StringIO()
        with contextlib.redirect_stderr(err), contextlib.redirect_stdout(io.StringIO()):
            code = mcpbar.main(["toggle-server", "wiki", "--off"])
        self.assertEqual(code, 2)
        self.assertIn("refused: settings.json is unreadable", err.getvalue())

    def test_битый_json_не_затирается_переключателем_инструмента(self):
        broken = '{ oops\n'
        self.write(broken)
        with self.assertRaises(mcpbar.Refused):
            mcpbar.toggle_tool("mcp__wiki__DeletePage", turn_off=True)
        self.assertEqual(self.read(), broken)

    def test_чужая_запись_между_чтением_и_заменой_не_теряется(self):
        """Блокировка держит только процессы панели. Claude Code и редактор её не берут.

        Чужая правка имитируется из backup_settings() — она и правда вызывается между
        чтением настроек и их заменой, так что окно тут настоящее, а не выдуманное.
        """
        self.write(json.dumps({"mine": 1}))
        original = mcpbar.backup_settings

        def someone_else_writes_first():
            result = original()
            with open(self.settings, "w") as fh:
                json.dump({"mine": 1, "theirs": 2}, fh)
            return result

        mcpbar.backup_settings = someone_else_writes_first
        try:
            with self.assertRaises(mcpbar.Refused):
                mcpbar.toggle_server("wiki", turn_off=True)
        finally:
            mcpbar.backup_settings = original
        with open(self.settings) as fh:
            self.assertEqual(json.load(fh), {"mine": 1, "theirs": 2})

    def test_symlink_на_dotfiles_остаётся_symlink(self):
        """Настройки часто симлинк в ~/dotfiles. os.replace заменял саму ссылку обычным
        файлом: оригинал в dotfiles оставался старым, а синхронизация тихо умирала."""
        target = os.path.join(self._dir.name, "dotfiles-settings.json")
        with open(target, "w") as fh:
            json.dump({"mine": 1}, fh)
        os.symlink(target, self.settings)
        self.assertTrue(mcpbar.toggle_server("wiki", turn_off=True))
        self.assertTrue(os.path.islink(self.settings), "симлинк заменён обычным файлом")
        with open(target) as fh:
            self.assertIn("deniedMcpServers", json.load(fh))


class ReportGlyphs(unittest.TestCase):
    def test_каждое_состояние_имеет_значок_и_цвет(self):
        """`/mcp-health` печатает GLYPH[state] по жёсткому индексу: состояние без значка
        роняет всю команду KeyError'ом. Первым таким стал unknown у HTTP-сервера проекта."""
        for state in (mcpbar.OK, mcpbar.FAILED, mcpbar.PENDING, mcpbar.AUTH,
                      mcpbar.OFF, mcpbar.UNKNOWN):
            self.assertIn(state, mcpbar.GLYPH)
            self.assertIn(state, mcpbar.COLOR)

    def test_каждое_состояние_из_разбора_печатается(self):
        """Разбор — единственное место, где состояния рождаются; печатать надо все."""
        for line in (
            "a: cmd - ✔ Connected",
            "b: cmd - ✘ Failed to connect",
            "c: cmd - ⏸ Pending approval",
            "d: https://x/mcp (HTTP) - ✔ Connected",
        ):
            got = mcpbar.parse_list_line(line)
            self.assertIsNotNone(got, line)
            self.assertIn(got["state"], mcpbar.GLYPH)


class UsageEndpoint(unittest.TestCase):
    """Разбор ответа api/oauth/usage. Сеть в тестах не участвует — только чистые функции."""

    def test_ответ_эндпоинта_превращается_в_формат_statusline(self):
        record = mcpbar.usage_record({
            "five_hour": {"utilization": 23.4, "resets_at": "2026-08-04T18:00:00+00:00"},
            "seven_day": {"utilization": 79.0, "resets_at": "2026-08-05T12:00:00Z"},
        }, now=1_785_850_000)
        self.assertEqual(record["source"], "oauth")
        # int, не float: Swift читает used_percentage как `as? Int`, дробное значение
        # молча выключает секцию лимитов при здоровом на вид файле.
        self.assertEqual(record["five_hour"]["used_percentage"], 23)
        self.assertEqual(record["seven_day"]["used_percentage"], 79)
        # ISO с таймзоной → epoch, обе нотации зоны.
        self.assertEqual(record["five_hour"]["resets_at"], 1_785_866_400)
        self.assertEqual(record["seven_day"]["resets_at"], 1_785_931_200)

    def test_неизвестные_окна_проходят_как_есть(self):
        record = mcpbar.usage_record({
            "five_hour": {"utilization": 1, "resets_at": None},
            "seven_day_opus": {"utilization": 55, "resets_at": None},
        }, now=1)
        self.assertIn("seven_day_opus", record)

    def test_окно_fable_берётся_из_массива_limits(self):
        """Реальная форма ответа: Fable — элемент limits[] с kind=weekly_scoped, не верхний
        ключ. Прочие верхние окна (тот же nimbus_quill) Fable не являются."""
        record = mcpbar.usage_record({
            "five_hour": {"utilization": 6, "resets_at": None},
            "seven_day": {"utilization": 60, "resets_at": None},
            "nimbus_quill": {"utilization": 0, "resets_at": None},
            "limits": [
                {"kind": "five_hour", "percent": 6},
                {"kind": "weekly_scoped", "percent": 12.4, "resets_at": "2026-09-13T07:00:00Z",
                 "is_active": True, "scope": {"model": {"display_name": "Fable"}}},
            ],
        }, now=1)
        self.assertEqual(record["seven_day_fable"],
                         {"used_percentage": 12, "resets_at": 1_789_282_800})
        self.assertIn("nimbus_quill", record)

    def test_массив_limits_без_fable_не_рождает_окно(self):
        record = mcpbar.usage_record({
            "five_hour": {"utilization": 6, "resets_at": None},
            "limits": [{"kind": "weekly_scoped", "percent": 3,
                        "scope": {"model": {"display_name": "Opus"}}}, "garbage", None],
        }, now=1)
        self.assertNotIn("seven_day_fable", record)

    def test_пустой_ответ_не_рождает_запись(self):
        self.assertIsNone(mcpbar.usage_record({}, now=1))
        self.assertIsNone(mcpbar.usage_record({"error": "x"}, now=1))
        self.assertIsNone(mcpbar.usage_record(None, now=1))

    def test_epoch_в_resets_at_проходит_без_изменений(self):
        # statusLine шлёт epoch — общий разборщик обязан понимать обе формы.
        self.assertEqual(mcpbar.parse_reset(1_785_866_400), 1_785_866_400)
        self.assertIsNone(mcpbar.parse_reset("not-a-date"))
        self.assertIsNone(mcpbar.parse_reset(None))


class UsageToken(unittest.TestCase):
    """Токен уходит на api.anthropic.com и никуда больше — обещание PRIVACY.md.

    urllib, в отличие от requests, переносит Authorization на новый хост при 302 как есть:
    одного редиректа со стороны эндпоинта, прокси или будущего переезда API хватало, чтобы
    Bearer лёг у чужого сервера. Проверяется двумя настоящими локальными серверами —
    подделка urlopen проверила бы только саму подделку.
    """

    def setUp(self):
        import http.server
        import threading

        self.seen = {}
        seen = self.seen

        class Target(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                seen["auth"] = self.headers.get("Authorization")
                body = b'{"five_hour": {"utilization": 5}}'
                self.send_response(200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *args):
                pass

        self.target = http.server.HTTPServer(("127.0.0.1", 0), Target)
        target_url = "http://127.0.0.1:%d/" % self.target.server_address[1]

        class Bouncer(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(302)
                self.send_header("Location", target_url)
                self.end_headers()

            def log_message(self, *args):
                pass

        self.bouncer = http.server.HTTPServer(("127.0.0.1", 0), Bouncer)
        for server in (self.target, self.bouncer):
            threading.Thread(target=server.serve_forever, daemon=True).start()

        self._dir = tempfile.TemporaryDirectory()
        self.saved = {k: getattr(home(k), k) for k in ("USAGE_URL", "LIMITS", "LIMITS_STATUS", "oauth_token")}
        mcpbar.USAGE_URL = "http://127.0.0.1:%d/" % self.bouncer.server_address[1]
        mcpbar.LIMITS = os.path.join(self._dir.name, "limits.json")
        mcpbar.LIMITS_STATUS = os.path.join(self._dir.name, "limits-status.json")
        mcpbar.oauth_token = lambda: "SECRET"

    def tearDown(self):
        for k, v in self.saved.items():
            setattr(home(k), k, v)
        for server in (self.target, self.bouncer):
            server.shutdown()
            server.server_close()
        self._dir.cleanup()

    def test_редирект_не_уносит_токен_на_другой_хост(self):
        mcpbar.fetch_limits()
        self.assertIsNone(self.seen.get("auth"), "Authorization уехал по редиректу")

    def test_редирект_считается_сбоем_а_не_данными(self):
        result = mcpbar.fetch_limits()
        # Через t(), не литералом: текст локализован, и на en-машине литерал зелёного
        # прогона не увидел бы.
        self.assertEqual(mcpbar.t("lim.failed", e="HTTPError"), result)
        self.assertFalse(os.path.exists(mcpbar.LIMITS))


class LimitsStatusFile(unittest.TestCase):
    """Каждый опрос оставляет limits-status.json: получилось или нет и почему.

    Приложение не читает stdout скрипта, а limits.json при сбое не трогается — поэтому
    выход из аккаунта Claude Code сутками выглядел как «цифры просто не двигаются». Файл
    состояния — единственный канал, по которому панель узнаёт причину.
    """

    def setUp(self):
        import http.server
        import threading

        class Target(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                body = b'{"five_hour": {"utilization": 5}}'
                self.send_response(200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *args):
                pass

        class Bouncer(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(302)
                self.send_header("Location", "http://127.0.0.1:1/")
                self.end_headers()

            def log_message(self, *args):
                pass

        self.target = http.server.HTTPServer(("127.0.0.1", 0), Target)
        self.bouncer = http.server.HTTPServer(("127.0.0.1", 0), Bouncer)
        for server in (self.target, self.bouncer):
            threading.Thread(target=server.serve_forever, daemon=True).start()
        self.target_url = "http://127.0.0.1:%d/" % self.target.server_address[1]
        self.bouncer_url = "http://127.0.0.1:%d/" % self.bouncer.server_address[1]

        self._dir = tempfile.TemporaryDirectory()
        self.saved = {k: getattr(home(k), k)
                      for k in ("USAGE_URL", "LIMITS", "LIMITS_STATUS", "oauth_token", "CONFIG")}
        mcpbar.USAGE_URL = self.target_url
        mcpbar.LIMITS = os.path.join(self._dir.name, "limits.json")
        mcpbar.LIMITS_STATUS = os.path.join(self._dir.name, "limits-status.json")
        mcpbar.oauth_token = lambda: "SECRET"
        # Удачный опрос пишет рядом account.json и берёт для него e-mail из ~/.claude.json:
        # настоящий файл человека тестам читать незачем.
        mcpbar.CONFIG = os.path.join(self._dir.name, "claude.json")

    def tearDown(self):
        for k, v in self.saved.items():
            setattr(home(k), k, v)
        for server in (self.target, self.bouncer):
            server.shutdown()
            server.server_close()
        self._dir.cleanup()

    def status(self):
        with open(mcpbar.LIMITS_STATUS) as fh:
            return json.load(fh)

    def test_успех_пишет_ok_после_limits_json(self):
        before = int(time.time())
        mcpbar.fetch_limits()
        self.assertTrue(os.path.exists(mcpbar.LIMITS))
        status = self.status()
        self.assertEqual(status["state"], "ok")
        self.assertEqual(status["provider"], "claude")
        self.assertEqual(status["detail"], "")
        self.assertIsInstance(status["ts"], int)
        self.assertGreaterEqual(status["ts"], before)
        self.assertEqual(stat.S_IMODE(os.stat(mcpbar.LIMITS_STATUS).st_mode), 0o600)

    def test_ok_пишется_строго_после_limits_json(self):
        """Порядок держал только комментарий в fetch_limits. «ok» рядом с прежними цифрами
        обещал бы свежесть, которой нет: панель гасит блок сбоя по этому статусу."""
        order = []
        real = mcpbar.write_json

        def spy(path, *args, **kwargs):
            order.append(os.path.basename(path))
            return real(path, *args, **kwargs)

        with mock.patch.object(mcpbar, "write_json", spy):
            mcpbar.fetch_limits()
        # account.json — последним: вспомогательный файл не задерживает ни цифры, ни их статус.
        self.assertEqual(order, ["limits.json", "limits-status.json", "account.json"])
        self.assertEqual(self.status()["state"], "ok")

    def test_сбой_записи_limits_json_не_оставляет_ok(self):
        mcpbar.write_limits_status("failed", "HTTPError")
        real = mcpbar.write_json

        def broken(path, *args, **kwargs):
            if path == mcpbar.LIMITS:
                raise OSError("disk full")
            return real(path, *args, **kwargs)

        with mock.patch.object(mcpbar, "write_json", broken):
            with self.assertRaises(OSError):
                mcpbar.fetch_limits()
        self.assertEqual(self.status()["state"], "failed")

    def test_без_токена_состояние_no_login_и_шов_для_swift(self):
        mcpbar.oauth_token = lambda: None
        mcpbar.fetch_limits()
        status = self.status()
        self.assertEqual(status["state"], "no-login")
        self.assertEqual(status["detail"], "no token")
        self.assertFalse(os.path.exists(mcpbar.LIMITS))

        # Артефакт для swift-стороны шва: model-проверка читает этот файл.
        repo = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        seam_dir = os.path.join(repo, "build", "seam")
        os.makedirs(seam_dir, exist_ok=True)
        shutil.copyfile(mcpbar.LIMITS_STATUS, os.path.join(seam_dir, "limits-status.json"))

    def test_сбой_пишет_failed_с_именем_исключения_и_не_трогает_limits(self):
        mcpbar.write_json(mcpbar.LIMITS, {"ts": 1, "source": "oauth",
                                          "five_hour": {"used_percentage": 42, "resets_at": None}})
        mcpbar.USAGE_URL = self.bouncer_url
        mcpbar.fetch_limits()
        status = self.status()
        self.assertEqual(status["state"], "failed")
        self.assertEqual(status["detail"], "HTTPError")
        self.assertEqual(mcpbar.read_json(mcpbar.LIMITS)["five_hour"]["used_percentage"], 42)

    def test_ответ_без_окон_состояние_empty(self):
        mcpbar.USAGE_URL = "data:application/json,{}"
        mcpbar.fetch_limits()
        self.assertEqual(self.status()["state"], "empty")
        self.assertFalse(os.path.exists(mcpbar.LIMITS))


class ClaudeLogin(unittest.TestCase):
    """Кнопка «Sign in to Claude Code»: скрипт пишет claude-login.command и отдаёт его `open`.

    Terminal открывает такой файл сам, без разрешения Automation. Сам вход здесь не идёт:
    `open` подменён, а файл исполняется с поддельным `claude`, который только записывает,
    с какими словами его позвали.
    """

    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.root = os.path.join(self.tmp, "control-bar")
        self.saved = {k: getattr(home(k), k) for k in ("ROOT", "CLAUDE_LOGIN_COMMAND", "LANG")}
        mcpbar.ROOT = self.root
        mcpbar.CLAUDE_LOGIN_COMMAND = os.path.join(self.root, "claude-login.command")
        mcpbar.LANG = "en"
        self.opened = []
        self.real_run = subprocess.run

        def fake_open(args, **kw):
            self.opened.append(args)
            return subprocess.CompletedProcess(args, 0, "", "")

        self.run_patch = mock.patch.object(subprocess, "run", fake_open)
        self.run_patch.start()

    def tearDown(self):
        self.run_patch.stop()
        for k, v in self.saved.items():
            setattr(home(k), k, v)
        shutil.rmtree(self.tmp, ignore_errors=True)

    def fake_claude(self, dirname="my bin"):
        """Поддельный бинарь в каталоге с пробелом: кавычки в .command должны его пережить."""
        path = os.path.join(self.tmp, dirname, "claude")
        os.makedirs(os.path.dirname(path))
        log = os.path.join(self.tmp, "claude-args")
        with open(path, "w") as fh:
            fh.write(f'#!/bin/bash\nprintf "%s\\n" "$*" > "{log}"\n')
        os.chmod(path, 0o700)
        return path, log

    def run_command_file(self):
        """Как Terminal: исполнить файл, stdin пустой — `read` не ждёт клавишу вечно."""
        return self.real_run(
            ["/bin/bash", mcpbar.CLAUDE_LOGIN_COMMAND],
            stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=30,
        )

    def test_найденный_бинарь_запускается_с_auth_login(self):
        claude, log = self.fake_claude()
        with mock.patch.object(mcpbar, "find_claude", return_value=claude):
            answer = mcpbar.claude_login()
        self.assertEqual(answer, "opened Terminal with claude auth login")
        self.assertEqual(self.opened, [["/usr/bin/open", mcpbar.CLAUDE_LOGIN_COMMAND]])
        self.assertEqual(stat.S_IMODE(os.stat(mcpbar.CLAUDE_LOGIN_COMMAND).st_mode), 0o700)
        self.assertEqual(stat.S_IMODE(os.stat(self.root).st_mode), 0o700)
        self.assertEqual(os.listdir(self.root), ["claude-login.command"])
        with open(mcpbar.CLAUDE_LOGIN_COMMAND) as fh:
            text = fh.read()
        self.assertTrue(text.startswith("#!/bin/bash\n"))
        self.assertIn(f"exec '{claude}' auth login", text)
        self.assertNotIn("not found", text)
        self.run_command_file()
        with open(log) as fh:
            self.assertEqual(fh.read().strip(), "auth login")

    def test_путь_с_долларом_и_кавычкой_доходит_до_bash_целым(self):
        """`$` внутри двойных кавычек bash раскрывает, а одинарную кавычку внутри одинарных
        не закрыть: путь надо экранировать, а не оборачивать."""
        claude, log = self.fake_claude("my $bin's")
        with mock.patch.object(mcpbar, "find_claude", return_value=claude):
            answer = mcpbar.claude_login()
        self.assertEqual(answer, "opened Terminal with claude auth login")
        ran = self.run_command_file()
        self.assertEqual(ran.returncode, 0, ran.stderr)
        with open(log) as fh:
            self.assertEqual(fh.read().strip(), "auth login")

    def test_относительный_путь_к_claude_не_попадает_в_команду(self):
        """shutil.which отвечает относительным путём, если в PATH есть «.»: что запустит файл,
        зависело бы от каталога, в котором Terminal его открыл."""
        with mock.patch.object(mcpbar, "find_claude", return_value="bin/claude"):
            answer = mcpbar.claude_login()
        self.assertEqual(answer, "claude not found — Terminal shows what to do")
        with open(mcpbar.CLAUDE_LOGIN_COMMAND) as fh:
            text = fh.read()
        self.assertNotIn("exec", text)
        self.assertNotIn("bin/claude", text)
        self.assertIn("not found", text)

    def test_без_бинаря_terminal_объясняет_и_ждёт_клавишу(self):
        """Terminal всё равно открывается: пустое окно с ошибкой, закрывшееся само, человек
        прочитать не успеет. Поэтому текст и ожидание клавиши, а не exec несуществующего."""
        with mock.patch.object(mcpbar, "find_claude", return_value=None):
            answer = mcpbar.claude_login()
        self.assertEqual(answer, "claude not found — Terminal shows what to do")
        self.assertEqual(self.opened, [["/usr/bin/open", mcpbar.CLAUDE_LOGIN_COMMAND]])
        self.assertEqual(stat.S_IMODE(os.stat(mcpbar.CLAUDE_LOGIN_COMMAND).st_mode), 0o700)
        with open(mcpbar.CLAUDE_LOGIN_COMMAND) as fh:
            text = fh.read()
        self.assertTrue(text.startswith("#!/bin/bash\n"))
        self.assertNotIn("exec", text)
        self.assertIn("read -r -n 1", text)
        shown = self.run_command_file()
        self.assertEqual(shown.stdout.strip(),
                         "Claude Code CLI not found. Install it, then run: claude auth login")

    def test_команда_claude_login_печатает_ответ_и_выходит_нулём(self):
        """Приложение stdout не читает, а ненулевой выход попадает в его лог как сбой."""
        import contextlib
        import io

        out = io.StringIO()
        with mock.patch.object(mcpbar, "find_claude", return_value=None), \
             contextlib.redirect_stdout(out):
            code = mcpbar.main(["claude-login"])
        self.assertEqual(code, 0)
        self.assertEqual(out.getvalue().strip(), "claude not found — Terminal shows what to do")
        self.assertEqual(len(self.opened), 1)

    def test_зависший_или_упавший_open_отвечает_текстом_а_не_traceback(self):
        """Ненулевой выход с traceback приложение пишет в лог как сбой бэкенда. Файл к этому
        моменту уже записан, и ответ называет его, чтобы запустить вручную."""
        import contextlib
        import io

        for exc in (subprocess.TimeoutExpired(["/usr/bin/open"], 30), OSError(5, "boom")):
            with self.subTest(exc=type(exc).__name__):
                out = io.StringIO()
                with mock.patch.object(subprocess, "run", side_effect=exc), \
                     mock.patch.object(mcpbar, "find_claude", return_value=None), \
                     contextlib.redirect_stdout(out):
                    code = mcpbar.main(["claude-login"])
                self.assertEqual(code, 0)
                self.assertIn(type(exc).__name__, out.getvalue())
                self.assertIn(mcpbar.CLAUDE_LOGIN_COMMAND, out.getvalue())
                self.assertTrue(os.path.exists(mcpbar.CLAUDE_LOGIN_COMMAND))


class ReadJsonShape(unittest.TestCase):
    """read_json сверяет форму с default: чужой файл с массивом наверху там, где ждали
    словарь, — это «данных нет», а не AttributeError на весь refresh.

    Класс бага чинился дважды точечно (кеш десктопа, ответ лимитов), а точек чтения чужих
    или руками правимых JSON — около пятнадцати; сверка типа в самой read_json закрывает
    их разом. default=None оставляет разбор как есть — три вызова осознанно различают
    «файла нет» и «форма не та» (project .mcp.json, backup_settings, statusline-restore).
    """

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()

    def tearDown(self):
        self._dir.cleanup()

    def put(self, content):
        path = os.path.join(self._dir.name, "f.json")
        with open(path, "w") as fh:
            fh.write(content)
        return path

    def test_массив_при_ожидании_словаря_это_default(self):
        self.assertEqual(mcpbar.read_json(self.put("[1, 2, 3]"), {}), {})

    def test_строка_при_ожидании_списка_это_default(self):
        self.assertEqual(mcpbar.read_json(self.put('"строка"'), []), [])

    def test_совпавшая_форма_проходит_как_есть(self):
        self.assertEqual(mcpbar.read_json(self.put('{"a": 1}'), {}), {"a": 1})

    def test_отсутствующий_файл_это_default(self):
        self.assertEqual(mcpbar.read_json(os.path.join(self._dir.name, "нет"), {}), {})

    def test_default_none_не_проверяет_форму(self):
        self.assertEqual(mcpbar.read_json(self.put("[1]")), [1])


class BackupPermissions(unittest.TestCase):
    """Бэкап секрета — тоже секрет, включая самый первый.

    Первый бэкап install.js рождался copyFileSync'ом и наследовал права оригинала того дня —
    на живой машине лежал 0644 с полным снимком settings.json, читаемый группой staff, то
    есть любым локальным пользователем. Ротация «чужое не трогает» — верно, но файл с нашим
    именным префиксом bak-control-bar наш: свип на каждом refresh обязан накрывать и его.
    """

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        tmp = self._dir.name
        self.saved = {k: getattr(home(k), k) for k in ("ROOT", "SETTINGS")}
        mcpbar.ROOT = os.path.join(tmp, "control-bar")
        mcpbar.SETTINGS = os.path.join(tmp, "settings.json")

    def tearDown(self):
        for k, v in self.saved.items():
            setattr(home(k), k, v)
        self._dir.cleanup()

    def put(self, path, mode):
        with open(path, "w") as fh:
            fh.write("{}")
        os.chmod(path, mode)

    def test_свип_забирает_у_группы_оба_вида_наших_бэкапов(self):
        self.put(mcpbar.SETTINGS, 0o600)
        ours_first = mcpbar.SETTINGS + ".bak-control-bar"
        ours_dated = mcpbar.SETTINGS + ".bak-control-bar-20260804-131800-000001"
        foreign = mcpbar.SETTINGS + ".bak-mine"
        for path in (ours_first, ours_dated, foreign):
            self.put(path, 0o644)

        mcpbar.secure_root()

        self.assertEqual(os.stat(ours_first).st_mode & 0o777, 0o600)
        self.assertEqual(os.stat(ours_dated).st_mode & 0o777, 0o600)
        self.assertEqual(os.stat(foreign).st_mode & 0o777, 0o644,
                         "чужой бэкап трогать нельзя")

    def test_симлинк_на_месте_бэкапа_не_чинит_права_по_ссылке(self):
        victim = os.path.join(self._dir.name, "victim.json")
        self.put(victim, 0o644)
        os.symlink(victim, mcpbar.SETTINGS + ".bak-control-bar")

        mcpbar.secure_root()

        self.assertEqual(os.stat(victim).st_mode & 0o777, 0o644,
                         "chmod ушёл по симлинку в чужой файл")


class ServerChildReaping(unittest.TestCase):
    """Опрошенный сервер не имеет права пережить опрос.

    finally делал terminate() без wait()/kill(): сервер, игнорирующий SIGTERM (или просто
    медленно умирающий), оставался жить. Кеш для неответившего не заполняется, поэтому его
    переопрашивают каждые ~10 минут — по свежему сироте за цикл, неделями.
    """

    def test_сервер_игнорирующий_sigterm_мёртв_к_возврату_функции(self):
        tmp = tempfile.TemporaryDirectory()
        pidfile = os.path.join(tmp.name, "pid")
        # Дважды живучий: SIGTERM игнорирует, закрытие stdin переживает вечным сном.
        stubborn = (
            "import os,signal,sys,time\n"
            f"open({pidfile!r},'w').write(str(os.getpid()))\n"
            "signal.signal(signal.SIGTERM, signal.SIG_IGN)\n"
            "sys.stdin.read()\n"
            "while True: time.sleep(1)\n"
        )
        config = {"command": "/usr/bin/python3", "args": ["-c", stubborn]}
        try:
            result = mcpbar.ask_server_for_tools("stubborn", config, timeout=2)
            self.assertIsNone(result)
            with open(pidfile) as fh:
                pid = int(fh.read())
            # kill(pid, 9) — сам и проба, и добивающий: успех значит «пережил» (и уже прибит,
            # сирота после провала не остаётся), ProcessLookupError — мёртв, как и должно.
            try:
                os.kill(pid, 9)
                self.fail("ребёнок пережил ask_server_for_tools")
            except ProcessLookupError:
                pass
        finally:
            tmp.cleanup()


class UsagePayloadDrift(unittest.TestCase):
    """Эндпоинт недокументирован — форма ответа может смениться в любой день.

    usage_record(payload) стоял ВНЕ try/except fetch_limits и предполагал словарь: JSON-массив
    вместо объекта ронял весь скрипт AttributeError'ом — вопреки его же контракту «молчалив
    при любом сбое» (Swift глотает вывод, лимиты просто тихо перестают обновляться). Тот же
    паттерн в connectors_from_desktop ронял весь refresh на неожиданном кеше десктопа.
    """

    def test_массив_вместо_объекта_это_none_а_не_краш(self):
        self.assertIsNone(mcpbar.usage_record([1, 2, 3]))
        self.assertIsNone(mcpbar.usage_record("строка"))
        self.assertIsNone(mcpbar.usage_record(42))

    def test_нечисловой_процент_пропускает_окно_не_роняя_остальные(self):
        record = mcpbar.usage_record({
            "five_hour": {"utilization": "N/A"},
            # json.loads пропускает голый Infinity-токен, а round(inf) кидает OverflowError —
            # не ValueError: одно такое окно роняло весь разбор вместо пропуска окна.
            "inf_window": {"utilization": float("inf")},
            "seven_day": {"utilization": 50},
        })
        self.assertIsNotNone(record)
        self.assertNotIn("five_hour", record)
        self.assertNotIn("inf_window", record)
        self.assertEqual(record["seven_day"]["used_percentage"], 50)

    def test_окно_со_служебным_именем_не_затирает_штамп(self):
        record = mcpbar.usage_record(
            {"ts": {"utilization": 5}, "five_hour": {"utilization": 7}}, now=1000)
        self.assertEqual(record["ts"], 1000)
        self.assertEqual(record["five_hour"]["used_percentage"], 7)

    def test_fetch_limits_переживает_массив_от_эндпоинта(self):
        # data:-URL вместо третьего локального HTTP-сервера в файле: build_opener открывает
        # их штатно, тем же путём с NoRedirect — проверено живым запуском.
        tmp = tempfile.TemporaryDirectory()
        saved = {k: getattr(home(k), k) for k in ("USAGE_URL", "LIMITS", "LIMITS_STATUS", "oauth_token")}
        mcpbar.USAGE_URL = "data:application/json,[1,2,3]"
        mcpbar.LIMITS = os.path.join(tmp.name, "limits.json")
        mcpbar.LIMITS_STATUS = os.path.join(tmp.name, "limits-status.json")
        mcpbar.oauth_token = lambda: "SECRET"
        try:
            result = mcpbar.fetch_limits()
            self.assertIsInstance(result, str)
            self.assertFalse(os.path.exists(mcpbar.LIMITS), "мусор не должен стать limits.json")
        finally:
            for k, v in saved.items():
                setattr(home(k), k, v)
            tmp.cleanup()

    def test_кеш_десктопа_с_неожиданными_формами_не_роняет_и_не_подбирает_мусор(self):
        """Дрейфнутый файл (массив наверху) пропускается переходом к следующему; внутри
        валидного не-словарные и безымянные элементы списка отбрасываются поштучно."""
        tmp = tempfile.TemporaryDirectory()
        saved = mcpbar.DESKTOP_SESSIONS
        mcpbar.DESKTOP_SESSIONS = tmp.name
        try:
            valid = os.path.join(tmp.name, "older-valid.json")
            with open(valid, "w") as fh:
                json.dump({"remoteMcpServersConfig": [
                    "не словарь",
                    {"uuid": "без-имени"},
                    {"name": "Figma", "uuid": "u1", "tools": []},
                ]}, fh)
            with open(os.path.join(tmp.name, "drifted.json"), "w") as fh:
                json.dump([{"это": "массив"}], fh)
            os.utime(valid, (1, 1))  # дрейфнутый свежее — его смотрят первым
            self.assertEqual(list(mcpbar.connectors_from_desktop()), ["Figma"])
        finally:
            mcpbar.DESKTOP_SESSIONS = saved
            tmp.cleanup()


class DescribeToolDrift(unittest.TestCase):
    """Кеш десктопа и ответ чужого сервера — не наши данные: строка на месте словаря
    на ЛЮБОМ уровне (инструмент, inputSchema, properties, required) — это «поля нет»,
    а не AttributeError на весь refresh (его stderr смотрит в DEVNULL — падение немое)."""

    def test_инструмент_не_словарём_даёт_пустышку(self):
        self.assertEqual(mcpbar.describe_tool("get_screenshot"),
                         {"name": "", "description": "", "params": []})

    def test_схема_не_словарём_даёт_пустые_параметры(self):
        tool = mcpbar.describe_tool({"name": "t", "inputSchema": "не схема"})
        self.assertEqual(tool["name"], "t")
        self.assertEqual(tool["params"], [])

    def test_properties_и_required_не_той_формы_не_роняют(self):
        tool = mcpbar.describe_tool({"name": "t", "inputSchema": {
            "properties": ["не", "словарь"], "required": "не список"}})
        self.assertEqual(tool["params"], [])

    def test_мусор_в_tools_коннектора_отбрасывается_поштучно(self):
        tmp = tempfile.TemporaryDirectory()
        saved = mcpbar.DESKTOP_SESSIONS
        mcpbar.DESKTOP_SESSIONS = tmp.name
        try:
            with open(os.path.join(tmp.name, "cache.json"), "w") as fh:
                json.dump({"remoteMcpServersConfig": [
                    {"name": "Figma", "uuid": "u1",
                     "tools": ["строка", {"name": "ok"}, {"без": "имени"}]},
                    {"name": "Linear", "uuid": "u2", "tools": {"не": "список"}},
                ]}, fh)
            connectors = mcpbar.connectors_from_desktop()
        finally:
            mcpbar.DESKTOP_SESSIONS = saved
            tmp.cleanup()
        self.assertEqual([t["name"] for t in connectors["Figma"]["tools"]], ["", "ok", ""])
        self.assertEqual(connectors["Linear"]["tools"], [])


class DescriptionsNegativeCache(unittest.TestCase):
    """Неответивший stdio-сервер — тоже результат опроса.

    Без записи каждый refresh (раз в ~10 минут) заново поднимал процесс сломанного сервера
    и высиживал его 20-секундный таймаут — вечно. Запись со сдвинутым в прошлое штампом
    возвращает попытку через FAILED_PROBE_RETRY, а не через сутки."""

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        root = self._dir.name
        self.saved = {k: getattr(home(k), k) for k in ("CONFIG", "SETTINGS", "DESCRIPTIONS")}
        mcpbar.CONFIG = os.path.join(root, "claude.json")
        mcpbar.SETTINGS = os.path.join(root, "settings.json")
        mcpbar.DESCRIPTIONS = os.path.join(root, "descriptions.json")
        with open(mcpbar.SETTINGS, "w") as fh:
            json.dump({}, fh)
        self.asked = []
        self._ask = mcpbar.ask_server_for_tools
        mcpbar.ask_server_for_tools = lambda name, config, **kw: self.asked.append(name)

    def tearDown(self):
        mcpbar.ask_server_for_tools = self._ask
        for key, value in self.saved.items():
            setattr(home(key), key, value)
        self._dir.cleanup()

    def config(self, servers):
        with open(mcpbar.CONFIG, "w") as fh:
            json.dump({"mcpServers": servers}, fh)

    def test_неответивший_stdio_не_переопрашивается_следующим_refresh(self):
        self.config({"молчун": {"command": "true"}})
        mcpbar.refresh_descriptions()
        mcpbar.refresh_descriptions()
        self.assertEqual(self.asked, ["молчун"])

    def test_попытка_возвращается_через_retry_а_не_через_сутки(self):
        self.config({"молчун": {"command": "true"}})
        mcpbar.refresh_descriptions()
        with open(mcpbar.DESCRIPTIONS) as fh:
            entry = json.load(fh)["молчун"]
        self.assertEqual(entry["tools"], [])
        expected = time.time() - mcpbar.DESCRIPTIONS_TTL + mcpbar.FAILED_PROBE_RETRY
        self.assertLess(abs(entry["ts"] - expected), 60)

    def test_remote_сервер_не_получает_негативную_запись(self):
        """ask_server_for_tools выходит из remote/SSE сразу — «неответивший» о нём не знает
        ничего, и запись глушила бы кеш коннекторов десктопа."""
        self.config({"коннектор": {"type": "http", "url": "https://example.com/mcp"}})
        mcpbar.refresh_descriptions()
        cached = mcpbar.read_json(mcpbar.DESCRIPTIONS, {})
        self.assertNotIn("коннектор", cached)

    def test_негативная_запись_отдаёт_слово_кешу_десктопа(self):
        """attach_tools: пустой список инструментов от опроса — «сервер молчит», и имена
        берутся из кеша десктопа, а не глушатся пустотой."""
        patched = {
            "counts_from_logs": lambda: {},
            "connectors_from_desktop": lambda: {"Figma": {"uuid": "u1", "tools": [
                {"name": "t1", "description": "d", "params": []}]}},
            "refresh_descriptions": lambda force=False: {
                "Figma": {"ts": 1, "v": mcpbar.DESCRIPTIONS_FORMAT, "tools": []}},
            "tool_names_from_transcripts": lambda: {},
        }
        saved = {k: getattr(home(k), k) for k in patched}
        for k, v in patched.items():
            setattr(home(k), k, v)
        try:
            servers = [{"name": "Figma"}]
            mcpbar.attach_tools(servers)
        finally:
            for k, v in saved.items():
                setattr(home(k), k, v)
        self.assertEqual(servers[0]["toolNames"], ["t1"])


class SettingsShapeDrift(unittest.TestCase):
    """settings.json правят руками: валидный JSON не той формы (список на месте словаря)
    обязан читаться как «данных нет» и НЕ редактироваться — не AttributeError в refresh
    и не «починка» чужой структуры своим переключателем."""

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self.settings = os.path.join(self._dir.name, "settings.json")
        self._saved = (mcpbar.SETTINGS, mcpbar.ROOT)
        mcpbar.SETTINGS = self.settings
        mcpbar.ROOT = os.path.join(self._dir.name, "control-bar")

    def tearDown(self):
        mcpbar.SETTINGS, mcpbar.ROOT = self._saved
        self._dir.cleanup()

    def write(self, data):
        with open(self.settings, "w") as fh:
            json.dump(data, fh)
        with open(self.settings, "rb") as fh:
            return fh.read()

    def test_permissions_списком_читается_как_пусто_и_не_редактируется(self):
        before = self.write({"permissions": ["mcp__x"]})
        self.assertEqual(mcpbar.denied_tools(), [])
        with self.assertRaises(mcpbar.Refused):
            mcpbar.toggle_tool("mcp__a__b", turn_off=True)
        with open(self.settings, "rb") as fh:
            self.assertEqual(fh.read(), before)

    def test_deny_строкой_читается_как_пусто_и_не_редактируется(self):
        before = self.write({"permissions": {"deny": "mcp__x"}})
        self.assertEqual(mcpbar.denied_tools(), [])
        with self.assertRaises(mcpbar.Refused):
            mcpbar.toggle_tool("mcp__a__b", turn_off=True)
        with open(self.settings, "rb") as fh:
            self.assertEqual(fh.read(), before)

    def test_нестроковые_правила_в_deny_пропускаются(self):
        self.write({"permissions": {"deny": [42, None, "mcp__wiki__Get"]}})
        self.assertEqual(mcpbar.denied_tools(), ["mcp__wiki__Get"])

    def test_deniedMcpServers_словарём_не_редактируется(self):
        before = self.write({"deniedMcpServers": {"wiki": True}})
        self.assertEqual(mcpbar.denied_servers(), [])
        with self.assertRaises(mcpbar.Refused):
            mcpbar.toggle_server("wiki", turn_off=True)
        with open(self.settings, "rb") as fh:
            self.assertEqual(fh.read(), before)

    def test_statusline_строкой_не_роняет_проверку(self):
        self.write({"statusLine": "echo сегмент"})
        current, ours = mcpbar.statusline_state()
        self.assertEqual(current, "")
        self.assertFalse(ours)


class ReportResilience(unittest.TestCase):
    """Записи сессий пишет Node-хук, лимиты — два разных источника: report() обязан
    пережить запись с pct без tokens/window и не-словарь на месте окна лимитов."""

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self._saved = mcpbar.STATE
        mcpbar.STATE = os.path.join(self._dir.name, "mcp.json")
        with open(mcpbar.STATE, "w") as fh:
            json.dump({
                "checked_at": time.time(),
                "servers": [],
                "sessions": [{"id": "abcd1234", "project": "проект", "entrypoint": "cli",
                              "ts": 1, "pct": 42}],
                "limits": {"ts": time.time(), "source": "oauth", "five_hour": 3,
                           "seven_day": {"used_percentage": 55, "resets_at": None},
                           "seven_day_fable": {"used_percentage": 17, "resets_at": None}},
            }, fh)

    def tearDown(self):
        mcpbar.STATE = self._saved
        self._dir.cleanup()

    def test_сессия_с_pct_без_tokens_не_роняет_отчёт(self):
        text = mcpbar.report()
        self.assertIn("42", text)

    def test_окно_лимитов_не_словарём_пропускается(self):
        text = mcpbar.report()
        self.assertIn("55", text)

    def test_недельное_окно_fable_показывается_своей_строкой(self):
        text = mcpbar.report()
        self.assertIn("Fable", text)
        self.assertIn(" 17%", text)


class SeamContract(unittest.TestCase):
    """Шов python→swift: mcp.json пишет настоящий refresh(), а не рукописная фикстура.

    До этого теста схему пинили дважды независимо — питон в своих тестах, свифт в своих,
    оба на выдуманных данных. Согласованное переименование ключа (toolNames, deniedTools,
    toolPrefix…) проходило все сьюты зелёными, а меню молча пустело. Здесь стабы стоят
    только на границе subprocess/сети; кеш описаний, deny-правила и кеш десктопа читает
    реальный код. Результат уезжает в build/seam/mcp.json — swift-ская model-проверка
    парсит именно его (запускать питон раньше свифта, CI так и делает).
    """

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        tmp = self._dir.name
        desktop = os.path.join(tmp, "desktop-sessions")
        os.makedirs(desktop)
        patched = {
            "ROOT": tmp,
            "STATE": os.path.join(tmp, "mcp.json"),
            "LIMITS": os.path.join(tmp, "limits.json"),
            "SESSIONS": os.path.join(tmp, "state.d"),
            "CONFIG": os.path.join(tmp, "claude.json"),
            "SETTINGS": os.path.join(tmp, "settings.json"),
            "NEEDS_AUTH": os.path.join(tmp, "needs-auth.json"),
            "LOCK": os.path.join(tmp, "refresh.lock"),
            "DESCRIPTIONS": os.path.join(tmp, "descriptions.json"),
            "DESKTOP_SESSIONS": desktop,
            "MCP_LOGS": os.path.join(tmp, "no-logs", "mcp-logs-*"),
            "TRANSCRIPTS": os.path.join(tmp, "no-transcripts", "*.jsonl"),
            # Сеть и Claude Code за границей: сам ответ health-check — фикстура,
            # всё после него — боевой код.
            "run_health_check": lambda cwd="/": (
                [
                    {"name": "wiki", "target": "", "status": "✔ Connected", "state": mcpbar.OK},
                    {"name": "claude.ai Figma", "target": "", "status": "✔ Connected",
                     "state": mcpbar.OK},
                ],
                None,
            ),
            "session_cwds": lambda: [],
            "model_windows": lambda: {},
        }
        self.saved = {k: getattr(home(k), k) for k in patched}
        for k, v in patched.items():
            setattr(home(k), k, v)

        write = mcpbar.write_json
        write(mcpbar.CONFIG, {"mcpServers": {"wiki": {"command": "true"}}})
        write(mcpbar.SETTINGS, {
            "permissions": {"deny": ["mcp__wiki__Delete", "mcp__b6d68fb1__get_screenshot"]},
            "deniedMcpServers": [{"serverName": "off-one"}],
        })
        write(mcpbar.NEEDS_AUTH, {"needs-oauth": True})
        # Свежий кеш с текущей версией формата — todo пуст, ни один сервер не поднимается.
        write(mcpbar.DESCRIPTIONS, {"wiki": {
            "ts": int(time.time()), "v": mcpbar.DESCRIPTIONS_FORMAT,
            "tools": [
                {"name": "Read", "description": "read a page",
                 "params": [{"name": "id", "type": "integer", "required": True,
                             "description": "page id"}]},
                {"name": "Write", "description": "write a page", "params": []},
                {"name": "Delete", "description": "delete a page", "params": []},
            ],
        }})
        # Кеш десктопа — источник uuid коннектора: правило deny собирается из него,
        # а не из отображаемого имени (реальный баг 0.5.0).
        write(os.path.join(desktop, "session.json"), {"remoteMcpServersConfig": [
            {"name": "Figma", "uuid": "b6d68fb1",
             "tools": [{"name": "get_screenshot", "description": "shot", "inputSchema": {}}]},
        ]})

    def tearDown(self):
        for k, v in self.saved.items():
            setattr(home(k), k, v)
        self._dir.cleanup()

    def test_схема_написанного_настоящим_refresh_закреплена_и_уезжает_свифту(self):
        data = mcpbar.refresh()

        self.assertEqual(
            sorted(data.keys()),
            ["auth", "checked_at", "denyRules", "limits", "servers", "sessions"],
            "верхний уровень mcp.json — ровно эти ключи, их читает MCPModel.swift",
        )
        by_name = {s["name"]: s for s in data["servers"]}
        wiki = by_name["wiki"]
        self.assertEqual(
            sorted(wiki.keys()),
            ["deniedTools", "disabled", "name", "source", "state", "status",
             "target", "toolDocs", "toolNames", "toolParams", "toolPrefix", "tools"],
            "инвентарь ключей сервера — то, что парсит MCPModel.server(from:)",
        )
        self.assertEqual(wiki["source"], "user")
        self.assertEqual(wiki["toolNames"], ["Delete", "Read", "Write"])
        self.assertEqual(wiki["deniedTools"], ["Delete"])
        self.assertEqual(wiki["toolParams"]["Read"][0]["required"], True)
        self.assertEqual(wiki["tools"], 3)
        # Приставка коннектора — uuid из кеша десктопа, не отображаемое имя.
        figma = by_name["claude.ai Figma"]
        self.assertEqual(figma["toolPrefix"], "b6d68fb1")
        self.assertEqual(figma["source"], "claude.ai")
        self.assertEqual(figma["deniedTools"], ["get_screenshot"])
        # Выключенный сервер воскресает строкой из deniedMcpServers.
        self.assertEqual(by_name["off-one"]["state"], mcpbar.OFF)
        self.assertTrue(by_name["off-one"]["disabled"])
        self.assertEqual(data["auth"], ["needs-oauth"])

        # Артефакт для swift-стороны шва: model-проверка читает этот файл.
        repo = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        seam_dir = os.path.join(repo, "build", "seam")
        os.makedirs(seam_dir, exist_ok=True)
        shutil.copyfile(mcpbar.STATE, os.path.join(seam_dir, "mcp.json"))


class CodexLimits(unittest.TestCase):
    """Лимиты Codex приходят из app-server; журналы сохраняют запасные измерения.

    Каждый случай здесь — форма, на которой наивный разбор либо врал числом, либо падал.
    """

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self.saved = {k: getattr(home(k), k)
                      for k in ("CODEX", "CODEX_ROLLOUTS", "CODEX_LIMITS", "CODEX_ROOT")}
        mcpbar_codex.CODEX = os.path.join(self._dir.name, ".codex")
        mcpbar_codex.CODEX_ROLLOUTS = os.path.join(mcpbar_codex.CODEX, "sessions", "*", "*", "*", "rollout-*.jsonl")
        mcpbar_codex.CODEX_ROOT = os.path.join(self._dir.name, "control-bar", "codex")
        self.root = os.path.join(self._dir.name, "control-bar")
        mcpbar_codex.CODEX_LIMITS = os.path.join(self.root, "codex", "limits.json")
        self.saved["ROOT"] = mcpbar.ROOT
        mcpbar.ROOT = self.root
        self.rpc = mock.patch.object(mcpbar_codex, "codex_rpc", return_value=(None, "timeout"))
        self.rpc_mock = self.rpc.start()
        self.addCleanup(self.rpc.stop)

    def tearDown(self):
        for key, value in self.saved.items():
            setattr(home(key), key, value)
        self._dir.cleanup()

    def rollout(self, name, lines, day="11"):
        path = os.path.join(mcpbar_codex.CODEX, "sessions", "2026", "09", day, name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as fh:
            for line in lines:
                fh.write((line if isinstance(line, str) else json.dumps(line)) + "\n")
        return path

    @staticmethod
    def token_count(primary, secondary=None, stamp="2026-09-11T10:00:00Z", plan=None):
        limits = {"primary": primary}
        if secondary is not None:
            limits["secondary"] = secondary
        if plan:
            limits["plan_type"] = plan
        return {"timestamp": stamp, "type": "event_msg",
                "payload": {"type": "token_count", "rate_limits": limits,
                            "info": {"total_token_usage": {"input_tokens": 10}}}}

    def test_live_api_replaces_cached_pools_with_authoritative_windows(self):
        os.makedirs(mcpbar_codex.CODEX)
        mcpbar_codex.secure_codex_root()
        mcpbar.write_json(mcpbar_codex.CODEX_LIMITS, {
            "ts": 1_789_000_000, "source": "rollout", "windows": [
                {"kind": "primary", "pool": "reserve", "ts": 1_789_000_000, "used_percentage": 96}]})
        self.rpc_mock.return_value = ({
            "rateLimits": {"primary": {"usedPercent": 99}},
            "rateLimitsByLimitId": {
                "codex": {"limitId": "codex", "planType": "pro", "primary": {
                    "usedPercent": 24, "windowDurationMins": 10080, "resetsAt": 1_793_132_700},
                    "secondary": None},
                "unrelated": {"primary": {"usedPercent": 77}},
            }}, None)
        with mock.patch.object(mcpbar_codex.time, "time", return_value=1_792_575_900):
            mcpbar_codex.fetch_codex_limits()
        # Второй вызов — e-mail для codex/account.json; оба чтения аккаунта только read-only.
        self.assertEqual(self.rpc_mock.call_args_list, [
            mock.call("account/rateLimits/read", read_only=True),
            mock.call("account/read", timeout=10, read_only=True)])
        written = mcpbar.read_json(mcpbar_codex.CODEX_LIMITS)
        self.assertEqual(written, {"ts": 1_792_575_900, "source": "app-server", "plan": "pro", "windows": [
            {"kind": "primary", "pool": "codex", "ts": 1_792_575_900, "used_percentage": 24,
             "window_minutes": 10080, "resets_at": 1_793_132_700}]})
        status_path = os.path.join(mcpbar_codex.CODEX_ROOT, "limits-status.json")
        self.assertEqual(mcpbar.read_json(status_path), {"ts": 1_792_575_900, "state": "ok", "detail": ""})
        self.assertEqual(stat.S_IMODE(os.stat(status_path).st_mode), 0o600)
        repo = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        os.makedirs(os.path.join(repo, "build", "seam"), exist_ok=True)
        shutil.copyfile(mcpbar_codex.CODEX_LIMITS, os.path.join(repo, "build", "seam", "codex-limits-api.json"))

    def test_api_legacy_and_known_reserve_keep_their_real_windows(self):
        ordinary = {"limitId": "codex", "planType": "plus", "primary": {
            "usedPercent": 12.4, "windowDurationMins": 300, "resetsAt": 1_800_000_000}}
        reserve = {"limitId": "base_model_inference", "limitName": "gpt-reserve", "primary": {
            "usedPercent": 8, "windowDurationMins": 1440, "resetsAt": 1_800_100_000}}
        for reply, expected in (({"rateLimits": ordinary}, [("codex", 12, 300)]),
                                ({"rateLimits": reserve}, [("reserve", 8, 1440)]),
                                ({"rateLimitsByLimitId": {"codex": ordinary, "base_model_inference": reserve}},
                                 [("codex", 12, 300), ("reserve", 8, 1440)])):
            with self.subTest(reply=reply):
                record = mcpbar_codex.codex_limits_record(reply, now=1_789_000_000, source="app-server")
                self.assertIsNotNone(record)
                self.assertEqual([(w["pool"], w["used_percentage"], w["window_minutes"])
                                  for w in record["windows"]], expected)
                self.assertTrue(all(w["resets_at"] >= 1_800_000_000 for w in record["windows"]))

    def test_free_and_go_primary_without_a_length_is_a_month(self):
        """T3 Code (codexUsageLimits.ts): у Free и Go первое окно — месяц, и Codex может не
        назвать его длину. Без неё панель подписала бы месячный лимит как «Session» без темпа."""
        def lengths(record):
            return [(w["pool"], w["kind"], w.get("window_minutes")) for w in record["windows"]]

        for plan, expected in (("free", 43200), ("go", 43200), ("plus", None), ("Free", None), (None, None)):
            with self.subTest(plan=plan):
                api = {"limitId": "codex", "primary": {"usedPercent": 24, "resetsAt": 1_800_000_000},
                       "secondary": {"usedPercent": 5}}
                rollout = {"primary": {"used_percent": 24}, "secondary": {"used_percent": 5}}
                if plan:
                    api["planType"], rollout["plan_type"] = plan, plan
                want = [("codex", "primary", expected), ("codex", "secondary", None)]
                for reply in ({"rateLimitsByLimitId": {"codex": api}}, {"rateLimits": api}):
                    self.assertEqual(lengths(mcpbar_codex.codex_limits_record(
                        reply, now=1_789_000_000, source="app-server")), want)
                self.assertEqual(lengths(mcpbar_codex.codex_limits_record(rollout, ts=1_789_000_000)), want)
        # Длина, которую Codex назвал сам, остаётся его длиной.
        self.assertEqual(lengths(mcpbar_codex.codex_limits_record({"rateLimits": {
            "planType": "free", "primary": {"usedPercent": 24, "windowDurationMins": 10080}}},
            now=1_789_000_000, source="app-server")), [("codex", "primary", 10080)])
        # Резервный пул — не первое окно тарифа: его длину никто не называл, и месяц ему не приписан.
        self.assertEqual(lengths(mcpbar_codex.codex_limits_record(
            {"primary": {"used_percent": 96}, "plan_type": "free"}, ts=1_789_000_000, model="gpt-reserve")),
            [("reserve", "primary", None)])
        self.assertEqual(lengths(mcpbar_codex.codex_limits_record({"rateLimitsByLimitId": {
            "codex": {"planType": "go", "primary": {"usedPercent": 1}},
            "base_model_inference": {"limitName": "gpt-reserve", "planType": "go",
                                     "primary": {"usedPercent": 8}}}},
            now=1_789_000_000, source="app-server")),
            [("codex", "primary", 43200), ("reserve", "primary", None)])

    def test_free_plan_month_reaches_the_file_on_both_paths(self):
        self.rollout("rollout-free.jsonl", [self.token_count({"used_percent": 40}, plan="free")])
        mcpbar_codex.fetch_codex_limits()
        written = mcpbar.read_json(mcpbar_codex.CODEX_LIMITS)
        self.assertEqual((written["source"], written["plan"]), ("rollout", "free"))
        self.assertEqual([(w["used_percentage"], w["window_minutes"]) for w in written["windows"]], [(40, 43200)])
        self.rpc_mock.return_value = ({"rateLimitsByLimitId": {"codex": {
            "limitId": "codex", "planType": "go", "primary": {"usedPercent": 7}, "secondary": None}}}, None)
        with mock.patch.object(mcpbar_codex.time, "time", return_value=1_792_575_900):
            mcpbar_codex.fetch_codex_limits()
        written = mcpbar.read_json(mcpbar_codex.CODEX_LIMITS)
        self.assertEqual((written["source"], written["plan"]), ("app-server", "go"))
        self.assertEqual([(w["used_percentage"], w["window_minutes"]) for w in written["windows"]], [(7, 43200)])

    def test_free_plan_month_survives_a_newer_rollout_snapshot_without_a_plan(self):
        """Тариф записи merge_codex_limits берёт из прежнего файла, когда в снимке его нет. Месяц
        решается по тому же тарифу, иначе подпись прыгала бы с «30 days» на «Session» в
        зависимости от того, какой путь сработал последним."""
        os.makedirs(mcpbar_codex.CODEX)
        self.rpc_mock.return_value = ({"rateLimitsByLimitId": {"codex": {
            "limitId": "codex", "planType": "free", "primary": {"usedPercent": 7}}}}, None)
        with mock.patch.object(mcpbar_codex.time, "time", return_value=1_789_000_000):
            mcpbar_codex.fetch_codex_limits()
        self.rpc_mock.return_value = (None, "timeout")
        self.rollout("rollout-newer.jsonl", [self.token_count({"used_percent": 9})])
        mcpbar_codex.fetch_codex_limits()
        written = mcpbar.read_json(mcpbar_codex.CODEX_LIMITS)
        self.assertEqual((written["source"], written["plan"]), ("rollout", "free"))
        self.assertEqual([(w["ts"], w["used_percentage"], w.get("window_minutes")) for w in written["windows"]],
                         [(1_789_120_800, 9, 43200)])

    def test_failed_api_keeps_newer_authoritative_cache_and_safe_status(self):
        self.rollout("rollout-older.jsonl", [self.token_count({"used_percent": 96})])
        mcpbar_codex.secure_codex_root()
        previous = {"ts": 1_792_575_900, "source": "app-server", "plan": "pro", "windows": [
            {"kind": "primary", "pool": "codex", "ts": 1_792_575_900, "used_percentage": 24}]}
        mcpbar.write_json(mcpbar_codex.CODEX_LIMITS, previous)
        for result, error, state in ((None, "raw sensitive server text", "failed"),
                                     ({"rateLimitsByLimitId": {}}, None, "empty")):
            with self.subTest(state=state):
                self.rpc_mock.return_value = result, error
                with mock.patch.object(mcpbar_codex.time, "time", return_value=1_792_576_000):
                    mcpbar_codex.fetch_codex_limits()
                self.assertEqual(mcpbar.read_json(mcpbar_codex.CODEX_LIMITS), previous)
                status = mcpbar.read_json(os.path.join(mcpbar_codex.CODEX_ROOT, "limits-status.json"))
                self.assertEqual(status, {"ts": 1_792_576_000, "state": state,
                                          "detail": "rpc_error" if error else "no_windows"})

    def test_api_invalid_or_unrelated_windows_are_not_zero_usage(self):
        for limit in ({"primary": {"usedPercent": True}},
                      {"primary": {"usedPercent": float("nan")}},
                      {"primary": None, "secondary": None}):
            with self.subTest(limit=limit):
                self.assertIsNone(mcpbar_codex.codex_limits_record(
                    {"rateLimitsByLimitId": {"codex": limit}}, now=10, source="app-server"))
        record = mcpbar_codex.codex_limits_record({"rateLimitsByLimitId": {
            "codex": {"primary": {"usedPercent": 0, "windowDurationMins": float("inf")}},
            "base_model_inference": {"limitName": "another-model", "primary": {"usedPercent": 42}},
        }}, now=10, source="app-server")
        self.assertEqual(record["windows"], [{"kind": "primary", "pool": "codex", "ts": 10,
                                              "used_percentage": 0, "resets_at": None}])

    def test_bad_timestamps_do_not_crash_or_make_rollouts_fresh(self):
        for stamp in (None, float("inf"), "not-a-date"):
            with self.subTest(stamp=stamp):
                self.rollout("rollout-undated.jsonl", [self.token_count({"used_percent": 96}, stamp=stamp)])
                mcpbar_codex.fetch_codex_limits()
                self.assertIsNone(mcpbar.read_json(mcpbar_codex.CODEX_LIMITS))
        record = mcpbar_codex.codex_limits_record({"rateLimits": {"primary": {
            "usedPercent": 24, "resetsAt": float("inf")}}}, now=10, source="app-server")
        self.assertEqual(record["windows"][0]["resets_at"], None)

    def test_repeated_fallback_does_not_restore_an_older_removed_reserve(self):
        self.rollout("rollout-fallback.jsonl", [self.token_count({"used_percent": 25})])
        mcpbar_codex.secure_codex_root()
        mcpbar.write_json(mcpbar_codex.CODEX_LIMITS, {
            "ts": 1_789_120_000, "source": "app-server", "windows": [
                self.window(ts=1_789_120_000, used=24)]})
        steps = {
            "codex": mcpbar_codex.codex_limits_record({"primary": {"used_percent": 25}}, ts=1_789_120_800),
            "reserve": mcpbar_codex.codex_limits_record({"primary": {"used_percent": 96}},
                                                        ts=1_789_000_000, model="gpt-reserve"),
        }
        with mock.patch.object(mcpbar_codex, "codex_snapshots", return_value=(steps, True)):
            for _ in range(2):
                mcpbar_codex.fetch_codex_limits()
                written = mcpbar.read_json(mcpbar_codex.CODEX_LIMITS)
                self.assertEqual([(w["pool"], w["used_percentage"]) for w in written["windows"]], [("codex", 25)])

    def test_окна_снимка_становятся_фактами(self):
        record = mcpbar_codex.codex_limits_record({
            "primary": {"used_percent": 12.4, "window_minutes": 300, "resets_at": 1_789_012_345},
            "secondary": {"used_percent": 58.6, "window_minutes": 10080, "resets_at": 1_789_500_000},
            "plan_type": "pro",
        }, ts=1_789_000_000)
        self.assertEqual(record["source"], "rollout")
        self.assertEqual(record["ts"], 1_789_000_000)
        self.assertEqual(record["plan"], "pro")
        self.assertEqual(record["windows"], [
            {"kind": "primary", "pool": "codex", "ts": 1_789_000_000, "used_percentage": 12,
             "window_minutes": 300, "resets_at": 1_789_012_345},
            {"kind": "secondary", "pool": "codex", "ts": 1_789_000_000, "used_percentage": 59,
             "window_minutes": 10080, "resets_at": 1_789_500_000},
        ])

    def test_процент_целый_как_у_claude(self):
        """Swift читает used_percentage как `as? Int`: дробь молча выключила бы окно."""
        record = mcpbar_codex.codex_limits_record({"primary": {"used_percent": 0.6}}, ts=1)
        self.assertIsInstance(record["windows"][0]["used_percentage"], int)
        self.assertEqual(record["windows"][0]["used_percentage"], 1)

    def test_на_free_плане_второго_окна_нет(self):
        """secondary_window приходит null — окно пропускается, а не рисуется нулём."""
        record = mcpbar_codex.codex_limits_record({"primary": {"used_percent": 3}, "secondary": None}, ts=1)
        self.assertEqual([w["kind"] for w in record["windows"]], ["primary"])

    def test_остаток_секунд_отсчитывается_от_снимка(self):
        """Старые сборки шлют «через сколько», а не «когда». Отсчёт от `сейчас` двигал бы
        сброс вперёд на каждый опрос — окно не сбрасывалось бы в панели никогда."""
        record = mcpbar_codex.codex_limits_record(
            {"primary": {"used_percent": 5, "resets_in_seconds": 600}}, ts=1_789_000_000)
        self.assertEqual(record["windows"][0]["resets_at"], 1_789_000_600)

    def test_битое_окно_не_уносит_соседнее(self):
        record = mcpbar_codex.codex_limits_record({
            "primary": {"used_percent": None},
            "secondary": {"used_percent": 40, "window_minutes": 10080},
        }, ts=1)
        self.assertEqual([w["kind"] for w in record["windows"]], ["secondary"])

    def test_неожиданная_форма_это_нет_данных(self):
        self.assertIsNone(mcpbar_codex.codex_limits_record(["primary"], ts=1))
        self.assertIsNone(mcpbar_codex.codex_limits_record({}, ts=1))
        self.assertIsNone(mcpbar_codex.codex_limits_record({"primary": "12%"}, ts=1))

    def test_берётся_последняя_запись_файла(self):
        path = self.rollout("rollout-2026-09-11T10-00-00-aaa.jsonl", [
            {"timestamp": "2026-09-11T10:00:00Z", "type": "session_meta", "payload": {"cwd": "/x"}},
            self.token_count({"used_percent": 10, "window_minutes": 300}),
            "{это не json",
            self.token_count({"used_percent": 20, "window_minutes": 300},
                             stamp="2026-09-11T11:00:00Z"),
        ])
        snapshot, ts, _model = mcpbar_codex.codex_file_snapshots(path)["codex"]
        self.assertEqual(snapshot["primary"]["used_percent"], 20)
        # Момент записи, а не время файла: панель показывает возраст цифр, и возраст
        # недельного снимка должен читаться неделей, а не «только что».
        self.assertEqual(ts, 1_789_124_400)   # 2026-09-11T11:00:00Z

    def test_empty_latest_snapshot_keeps_previous_measurement(self):
        for context in ([], [{"type": "turn_context", "payload": {"model": "gpt-6-sol"}}]):
            with self.subTest(context=context):
                path = self.rollout("rollout-empty-last.jsonl", context + [
                    self.token_count({"used_percent": 21, "window_minutes": 10080}),
                    self.token_count(None, stamp="2026-09-11T11:00:00Z"),
                ])
                snapshot, ts, model = mcpbar_codex.codex_file_snapshots(path)["codex"]
                record = mcpbar_codex.codex_limits_record(snapshot, ts=ts, model=model)
                self.assertIsNotNone(record)
                self.assertEqual(record["windows"][0]["used_percentage"], 21)
                self.assertEqual(record["ts"], 1_789_120_800)

    def test_резервная_модель_помечает_запись(self):
        """Кончился обычный лимит — Codex уводит сессию на резервную модель, и снимок в файле
        начинает мерить ДРУГОЙ пул. limit_id у обоих пулов одинаковый ("codex"), так что
        отличает их только модель хода: без пометки панель показала бы резервные проценты
        как обычные, и 100% выжранного пятичасового окна остались бы невидимыми."""
        record = mcpbar_codex.codex_limits_record(
            {"primary": {"used_percent": 13, "window_minutes": 10080}},
            ts=1, model="gpt-reserve")
        self.assertEqual([w["pool"] for w in record["windows"]], ["reserve"])

    def test_обычная_модель_ничего_не_помечает(self):
        record = mcpbar_codex.codex_limits_record(
            {"primary": {"used_percent": 13, "window_minutes": 300}}, ts=1, model="gpt-5.6-terra")
        self.assertEqual([w["pool"] for w in record["windows"]], ["codex"])

    def test_модель_снимка_берётся_из_хода_а_не_из_всего_файла(self):
        """Сессия начинается на обычной модели и переезжает на резервную, когда лимит кончился.
        Мерить надо модель ПОСЛЕДНЕГО хода: первая строка файла сказала бы, что пул обычный,
        когда он уже резервный."""
        path = self.rollout("rollout-2026-09-11T10-00-00-mix.jsonl", [
            {"timestamp": "2026-09-11T10:00:00Z", "type": "turn_context",
             "payload": {"turn_id": "1", "model": "gpt-5.6-terra"}},
            self.token_count({"used_percent": 10, "window_minutes": 300}),
            {"timestamp": "2026-09-11T11:00:00Z", "type": "turn_context",
             "payload": {"turn_id": "2", "model": "gpt-reserve"}},
            self.token_count({"used_percent": 13, "window_minutes": 10080},
                             stamp="2026-09-11T11:00:00Z"),
        ])
        found = mcpbar_codex.codex_file_snapshots(path)
        self.assertEqual(found["reserve"][0]["primary"]["used_percent"], 13)
        self.assertEqual(found["reserve"][2], "gpt-reserve")
        # И обычный снимок того же файла — тот, что был до переезда на резерв. Резервный ход
        # перестаёт присылать обычные окна вовсе, так что взять их больше неоткуда.
        self.assertEqual(found["codex"][0]["primary"]["used_percent"], 10)

    def test_свежий_файл_побеждает_а_архив_пропускается(self):
        old = self.rollout("rollout-2026-09-10T10-00-00-old.jsonl",
                           [self.token_count({"used_percent": 10})], day="10")
        new = self.rollout("rollout-2026-09-11T10-00-00-new.jsonl",
                           [self.token_count({"used_percent": 90})])
        os.utime(old, (1_000_000, 1_000_000))
        os.utime(new, (2_000_000, 2_000_000))
        # Сжатый архив рядом: распаковывать его незачем, живой файл всегда plain.
        with open(new.replace(".jsonl", ".jsonl.zst"), "wb") as fh:
            fh.write(b"\x28\xb5\x2f\xfd")
        self.assertEqual(mcpbar_codex.newest_rollout(), new)

    def test_без_codex_ничего_не_пишется(self):
        self.assertIn("~/.codex", mcpbar_codex.fetch_codex_limits())
        self.assertFalse(os.path.exists(mcpbar_codex.CODEX_LIMITS))

    def test_файл_пишется_только_владельцу(self):
        """Каталог состояния общий для staff-группы: проценты лимитов аккаунта — не для всех."""
        self.rollout("rollout-2026-09-11T10-00-00-aaa.jsonl", [
            # Сбросы позже самой записи: снимок с окном, которое уже закрылось, Swift
            # выбрасывает, и шов проверял бы пустоту вместо разбора.
            self.token_count({"used_percent": 7, "window_minutes": 300, "resets_at": 1_789_124_400},
                             {"used_percent": 42, "window_minutes": 10080,
                              "resets_at": 1_789_700_000}, plan="pro"),
        ])
        mcpbar_codex.fetch_codex_limits()
        with open(mcpbar_codex.CODEX_LIMITS) as fh:
            written = json.load(fh)
        self.assertEqual([w["used_percentage"] for w in written["windows"]], [7, 42])
        self.assertEqual(stat.S_IMODE(os.stat(mcpbar_codex.CODEX_LIMITS).st_mode), 0o600)
        # И оба каталога до него: makedirs со своим mode закрывает только последний, а
        # промежуточный ~/.claude/control-bar на свежей машине оставался бы 0755.
        for directory in (self.root, os.path.dirname(mcpbar_codex.CODEX_LIMITS)):
            self.assertEqual(stat.S_IMODE(os.stat(directory).st_mode), 0o700, directory)

        # Артефакт для swift-стороны шва: model-проверка парсит ровно этот файл.
        repo = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        seam_dir = os.path.join(repo, "build", "seam")
        os.makedirs(seam_dir, exist_ok=True)
        shutil.copyfile(mcpbar_codex.CODEX_LIMITS, os.path.join(seam_dir, "codex-limits.json"))

    def test_резерв_доезжает_до_файла(self):
        """Сквозь весь путь: ход на резервной модели → пометка в codex/limits.json. Swift-сторона
        шва читает ровно этот файл и по пометке подписывает окно резервным."""
        self.rollout("rollout-2026-09-11T10-00-00-res.jsonl", [
            {"timestamp": "2026-09-11T10:00:00Z", "type": "turn_context",
             "payload": {"turn_id": "1", "model": "gpt-reserve"}},
            self.token_count({"used_percent": 13, "window_minutes": 10080,
                              "resets_at": 1_789_700_000}, plan="plus"),
        ])
        mcpbar_codex.fetch_codex_limits()
        with open(mcpbar_codex.CODEX_LIMITS) as fh:
            written = json.load(fh)
        self.assertEqual([w["pool"] for w in written["windows"]], ["reserve"])
        repo = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        seam_dir = os.path.join(repo, "build", "seam")
        os.makedirs(seam_dir, exist_ok=True)
        shutil.copyfile(mcpbar_codex.CODEX_LIMITS,
                        os.path.join(seam_dir, "codex-limits-reserve.json"))


    # ─── память по пулам ───────────────────────────────────────────────────────────────
    #
    # Codex в резерве присылает снимок ТОЛЬКО резервного пула: `primary` меряет резерв, а
    # `secondary` приходит пустым. Проверено на живых файлах 13 сентября 2026 — обычное
    # пятичасовое окно и обычное недельное из снимка исчезают целиком. Файл, который просто
    # копировал последний снимок, вместе с ними терял и знание о том, что эти окна существуют:
    # сброс пятичасового проходил, а сказать об этом панели было нечем. Поэтому файл хранит
    # последний замер ПО КАЖДОМУ ПУЛУ, а свежий снимок обновляет только свой.

    @staticmethod
    def window(kind="primary", pool="codex", ts=1_789_000_000, used=10,
               minutes=300, resets=1_789_100_000):
        return {"kind": kind, "pool": pool, "ts": ts, "used_percentage": used,
                "window_minutes": minutes, "resets_at": resets}

    def test_резервный_снимок_не_затирает_обычные_окна(self):
        previous = {"ts": 1_789_000_000, "source": "rollout", "plan": "plus", "windows": [
            self.window("primary", used=97, minutes=300, resets=1_789_018_681),
            self.window("secondary", used=15, minutes=10080, resets=1_789_605_481),
        ]}
        fresh = {"ts": 1_789_018_588, "source": "rollout", "plan": "plus", "windows": [
            self.window("primary", pool="reserve", ts=1_789_018_588, used=29,
                        minutes=10080, resets=1_789_616_476),
        ]}
        merged = mcpbar_codex.merge_codex_limits(previous, fresh)
        self.assertEqual([(w["pool"], w["kind"], w["used_percentage"]) for w in merged["windows"]],
                         [("codex", "primary", 97), ("codex", "secondary", 15),
                          ("reserve", "primary", 29)])

    def test_обычный_снимок_возвращает_свои_окна_на_место(self):
        """И не трогает запомненный резерв: его недельное окно живёт своим сроком."""
        previous = {"ts": 1_789_018_588, "source": "rollout", "windows": [
            self.window("primary", used=97, resets=1_789_018_681),
            self.window("primary", pool="reserve", ts=1_789_018_588, used=29,
                        minutes=10080, resets=1_789_616_476),
        ]}
        fresh = {"ts": 1_789_020_000, "source": "rollout", "windows": [
            self.window("primary", ts=1_789_020_000, used=4, resets=1_789_038_000),
        ]}
        merged = mcpbar_codex.merge_codex_limits(previous, fresh)
        self.assertEqual([(w["pool"], w["used_percentage"]) for w in merged["windows"]],
                         [("codex", 4), ("reserve", 29)])

    def test_смена_подписки_не_оставляет_старое_недельное_окно(self):
        previous = {"ts": 1_789_000_000, "source": "rollout", "plan": "pro", "windows": [
            self.window("primary", used=15, minutes=300),
            self.window("secondary", used=15, minutes=10080, resets=1_789_605_481),
            self.window("primary", pool="reserve", minutes=10080, resets=1_789_616_476),
        ]}
        fresh = mcpbar_codex.codex_limits_record({
            "primary": {"used_percent": 7, "window_minutes": 10080,
                        "resets_at": 1_789_621_616},
            "secondary": None, "plan_type": "pro",
        }, ts=1_789_020_000)
        merged = mcpbar_codex.merge_codex_limits(previous, fresh)
        self.assertEqual(merged["windows"], [
            self.window("primary", ts=1_789_020_000, used=7, minutes=10080,
                        resets=1_789_621_616),
            previous["windows"][2],
        ])
        self.assertEqual(mcpbar_codex.merge_codex_limits(merged, fresh), merged)

    def test_старый_снимок_не_возвращает_удалённое_окно(self):
        previous = {"ts": 1_789_020_000, "source": "rollout", "windows": [
            self.window("primary", ts=1_789_020_000, used=7, minutes=10080,
                        resets=1_789_621_616),
            self.window("primary", pool="reserve", minutes=10080, resets=1_789_616_476),
        ]}
        stale = {"ts": 1_789_010_000, "source": "rollout", "windows": [
            self.window("primary", ts=1_789_010_000, used=15, minutes=300),
            self.window("secondary", ts=1_789_010_000, used=15, minutes=10080,
                        resets=1_789_605_481),
        ]}
        merged = mcpbar_codex.merge_codex_limits(previous, stale)
        self.assertEqual(merged, previous)

    def test_возраст_записи_это_свежайший_замер_обычного_пула(self):
        """Подпись «measured N min ago» одна на группу, а резерв после смены подписки может
        неделями не обновляться: по самому старому окну панель писала «28d ago» при живых
        цифрах обычного пула. Окна пула «codex» и решают, свежи ли цифры."""
        stale_reserve = self.window("primary", pool="reserve", ts=1_789_000_000, minutes=10080,
                                    resets=1_789_616_476)
        fresh_ordinary = self.window("primary", ts=1_789_020_000)
        merged = mcpbar_codex.merge_codex_limits(
            {"ts": 1_789_000_000, "source": "rollout", "windows": [stale_reserve]},
            {"ts": 1_789_020_000, "source": "rollout", "windows": [fresh_ordinary]})
        self.assertEqual(merged["ts"], 1_789_020_000)
        # Swift решает «окно закончилось» по замеру самого окна, а не по корню.
        self.assertEqual({(w["pool"], w["ts"]) for w in merged["windows"]},
                         {("codex", 1_789_020_000), ("reserve", 1_789_000_000)})
        # Свежий резерв не омолаживает обычные окна, снятые утром.
        merged = mcpbar_codex.merge_codex_limits(
            {"ts": 1_789_000_000, "source": "rollout", "windows": [self.window()]},
            {"ts": 1_789_020_000, "source": "rollout", "windows": [
                self.window("primary", pool="reserve", ts=1_789_020_000, minutes=10080,
                            resets=1_789_616_476)]})
        self.assertEqual(merged["ts"], 1_789_000_000)

    def test_без_обычного_пула_возраст_это_свежайший_замер_резерва(self):
        """Нечего противопоставлять: единственные окна — резервные, их замер и есть возраст.
        Окна пула могут нести разные замеры (файл прошлой версии, ручная правка) — берётся
        свежайший, а не самый старый."""
        fresh = {"ts": 1_789_020_000, "source": "rollout", "windows": [
            self.window("primary", pool="reserve", ts=1_789_010_000, minutes=10080,
                        resets=1_789_616_476),
            self.window("secondary", pool="reserve", ts=1_789_020_000, minutes=10080,
                        resets=1_789_616_476),
        ]}
        self.assertEqual(mcpbar_codex.merge_codex_limits(None, fresh)["ts"], 1_789_020_000)

    def test_файл_прошлой_версии_переезжает_без_потери(self):
        """До этой версии пул стоял пометкой на всей записи, а момент замера был один на файл.
        Первый же опрос после обновления обязан прочитать такой файл, а не выбросить его."""
        previous = {"ts": 1_789_018_588, "source": "rollout", "reserve": True, "windows": [
            {"kind": "primary", "used_percentage": 29, "window_minutes": 10080,
             "resets_at": 1_789_616_476},
        ]}
        fresh = {"ts": 1_789_020_000, "source": "rollout", "windows": [
            self.window("primary", ts=1_789_020_000, used=4, resets=1_789_038_000),
        ]}
        merged = mcpbar_codex.merge_codex_limits(previous, fresh)
        self.assertEqual([(w["pool"], w["used_percentage"], w["ts"]) for w in merged["windows"]],
                         [("codex", 4, 1_789_020_000), ("reserve", 29, 1_789_018_588)])

    def test_битый_предыдущий_файл_не_мешает_свежему_снимку(self):
        fresh = {"ts": 1_789_020_000, "source": "rollout",
                 "windows": [self.window(ts=1_789_020_000)]}
        for previous in (None, [], {"windows": "нет"}, {"windows": ["строка"]}):
            self.assertEqual(mcpbar_codex.merge_codex_limits(previous, fresh), fresh, previous)

    def test_обычные_окна_ищутся_в_прошлых_сессиях(self):
        """Панель, впервые открытая уже на резерве, обязана показать обычные окна.

        Сессия на резерве не присылает их совсем, а хвост свежего файла может целиком
        состоять из резервных ходов — так и было 13 сентября 2026 на файле в 17 МБ. Тогда
        последний обычный замер лежит в ПРЕДЫДУЩЕЙ сессии, и взять его больше неоткуда.
        """
        old = self.rollout("rollout-2026-09-11T09-00-00-was.jsonl", [
            {"timestamp": "2026-09-11T09:00:00Z", "type": "turn_context",
             "payload": {"turn_id": "1", "model": "gpt-5.6-terra"}},
            self.token_count({"used_percent": 97, "window_minutes": 300,
                              "resets_at": 1_789_124_400},
                             {"used_percent": 15, "window_minutes": 10080,
                              "resets_at": 1_789_700_000},
                             stamp="2026-09-11T09:00:00Z", plan="plus"),
        ])
        now = self.rollout("rollout-2026-09-11T10-00-00-res.jsonl", [
            {"timestamp": "2026-09-11T10:00:00Z", "type": "turn_context",
             "payload": {"turn_id": "1", "model": "gpt-reserve"}},
            self.token_count({"used_percent": 29, "window_minutes": 10080,
                              "resets_at": 1_789_800_000}, plan="plus"),
        ])
        os.utime(old, (1_000_000, 1_000_000))
        os.utime(now, (2_000_000, 2_000_000))
        mcpbar_codex.fetch_codex_limits()
        with open(mcpbar_codex.CODEX_LIMITS) as fh:
            written = json.load(fh)
        self.assertEqual([(w["pool"], w["kind"], w["used_percentage"]) for w in written["windows"]],
                         [("codex", "primary", 97), ("codex", "secondary", 15),
                          ("reserve", "primary", 29)])

    def test_снимок_без_своего_хода_не_считается_обычным(self):
        """Хвост файла обрывается посреди сессии, и у самых старых снимков в нём своей записи
        turn_context уже нет. Пул их неизвестен — а назвать неизвестное обычным значит выдать
        резервные проценты за обычные. Проверено на живом файле 13 сентября 2026: 23%
        резервного пула уехали в файл как обычное недельное окно ровно этим путём."""
        path = self.rollout("rollout-2026-09-11T10-00-00-cut.jsonl", [
            # Самый старый снимок хвоста: его ход остался за границей чтения.
            self.token_count({"used_percent": 23, "window_minutes": 10080},
                             stamp="2026-09-11T09:00:00Z"),
            {"timestamp": "2026-09-11T10:00:00Z", "type": "turn_context",
             "payload": {"turn_id": "1", "model": "gpt-reserve"}},
            self.token_count({"used_percent": 29, "window_minutes": 10080}),
        ])
        self.assertEqual(list(mcpbar_codex.codex_file_snapshots(path)), ["reserve"])

    def test_хвост_без_единого_хода_читается_как_прежде(self):
        """Записи turn_context в хвосте нет вовсе — значит, и следов резервной сессии нет.
        Так этот файл читался и до появления пулов, и ломать это незачем."""
        path = self.rollout("rollout-2026-09-11T10-00-00-plain.jsonl", [
            self.token_count({"used_percent": 12, "window_minutes": 300}),
        ])
        found = mcpbar_codex.codex_file_snapshots(path)
        self.assertEqual(list(found), ["codex"])
        self.assertEqual(found["codex"][0]["primary"]["used_percent"], 12)

    def test_cached_pool_does_not_hide_newer_rollout(self):
        old = self.rollout("rollout-previous.jsonl", [self.token_count({"used_percent": 21})])
        latest = self.rollout("rollout-latest.jsonl", [self.token_count(None)])
        os.utime(old, (1_000_000, 1_000_000))
        os.utime(latest, (2_000_000, 2_000_000))
        mcpbar_codex.secure_codex_root()
        mcpbar.write_json(mcpbar_codex.CODEX_LIMITS, {
            "ts": 1, "source": "rollout", "windows": [
                {"kind": "primary", "pool": "codex", "ts": 1, "used_percentage": 96}]})
        mcpbar_codex.fetch_codex_limits()
        found = mcpbar.read_json(mcpbar_codex.CODEX_LIMITS)
        self.assertEqual(found["windows"][0]["used_percentage"], 21)
        self.assertEqual(found["ts"], 1_789_120_800)

    def test_пустой_снимок_не_останавливает_поиск(self):
        """Codex пишет снимок и на ходах, где мерить нечего: `primary` и `secondary` приходят
        пустыми. Такой снимок принимали за найденный обычный пул, и поиск замирал на первом же
        коротком ходе, не дойдя до сессии с настоящими окнами. Проверено на живых файлах
        13 сентября 2026 — панель так и осталась с одной резервной шкалой."""
        files = [
            ("res", [{"timestamp": "2026-09-11T12:00:00Z", "type": "turn_context",
                      "payload": {"turn_id": "1", "model": "gpt-reserve"}},
                     self.token_count({"used_percent": 29, "window_minutes": 10080},
                                      stamp="2026-09-11T12:00:00Z")]),
            ("nil", [{"timestamp": "2026-09-11T11:00:00Z", "type": "turn_context",
                      "payload": {"turn_id": "1", "model": "gpt-5.6-terra"}},
                     self.token_count(None, stamp="2026-09-11T11:00:00Z")]),
            ("real", [{"timestamp": "2026-09-11T10:00:00Z", "type": "turn_context",
                       "payload": {"turn_id": "1", "model": "gpt-5.6-terra"}},
                      self.token_count({"used_percent": 97, "window_minutes": 300},
                                       stamp="2026-09-11T10:00:00Z")]),
        ]
        for at, (name, lines) in enumerate(files):
            path = self.rollout(f"rollout-2026-09-11T10-00-00-{name}.jsonl", lines)
            os.utime(path, (3_000_000 - at, 3_000_000 - at))
        mcpbar_codex.fetch_codex_limits()
        with open(mcpbar_codex.CODEX_LIMITS) as fh:
            written = json.load(fh)
        self.assertEqual([(w["pool"], w["used_percentage"]) for w in written["windows"]],
                         [("codex", 97), ("reserve", 29)])

    def test_newest_measurement_wins_over_file_modification_time(self):
        recently_touched = self.rollout("rollout-touched.jsonl", [
            {"type": "turn_context", "payload": {"model": "gpt-6-sol"}},
            self.token_count({"used_percent": 96}, stamp="2026-09-11T10:00:00Z"),
            {"type": "turn_context", "payload": {"model": "gpt-reserve"}},
            self.token_count({"used_percent": 8}, stamp="2026-09-11T12:00:00Z"),
        ])
        newer_measurement = self.rollout("rollout-measured.jsonl", [
            {"type": "turn_context", "payload": {"model": "gpt-6-sol"}},
            self.token_count({"used_percent": 24}, stamp="2026-09-11T11:00:00Z"),
            {"type": "turn_context", "payload": {"model": "gpt-reserve"}},
            self.token_count({"used_percent": 7}, stamp="2026-09-11T11:30:00Z"),
        ])
        os.utime(recently_touched, (2_000_000, 2_000_000))
        os.utime(newer_measurement, (1_000_000, 1_000_000))
        found, _ = mcpbar_codex.codex_snapshots()
        self.assertEqual(found["codex"]["windows"][0]["used_percentage"], 24)
        self.assertEqual(found["codex"]["ts"], 1_789_124_400)
        self.assertEqual(found["reserve"]["windows"][0]["used_percentage"], 8)
        self.assertEqual(found["reserve"]["ts"], 1_789_128_000)

    def test_rollout_scan_is_bounded_to_twelve_files(self):
        """При недоступном API поиск свежего измерения ограничен двенадцатью файлами."""
        seen = []
        real = mcpbar_codex.codex_file_snapshots

        def counting(path):
            seen.append(path)
            return real(path)

        for name in range(14):
            path = self.rollout(f"rollout-2026-09-11T10-00-00-{name}.jsonl", [
                {"timestamp": "2026-09-11T10:00:00Z", "type": "turn_context",
                 "payload": {"turn_id": "1", "model": "gpt-5.6-terra"}},
                self.token_count({"used_percent": 10, "window_minutes": 300}),
            ])
            os.utime(path, (1_000_000 + name, 1_000_000 + name))
        mcpbar_codex.codex_file_snapshots = counting
        try:
            mcpbar_codex.fetch_codex_limits()
        finally:
            mcpbar_codex.codex_file_snapshots = real
        self.assertEqual(len(seen), 12, seen)

    def test_память_доезжает_до_файла(self):
        """Сквозь весь путь: обычный ход, потом резервный — в файле остаются оба пула."""
        first = self.rollout("rollout-2026-09-11T10-00-00-one.jsonl", [
            self.token_count({"used_percent": 97, "window_minutes": 300,
                              "resets_at": 1_789_124_400},
                             {"used_percent": 15, "window_minutes": 10080,
                              "resets_at": 1_789_700_000}, plan="plus"),
        ])
        os.utime(first, (1_000_000, 1_000_000))
        mcpbar_codex.fetch_codex_limits()
        second = self.rollout("rollout-2026-09-11T11-00-00-two.jsonl", [
            {"timestamp": "2026-09-11T11:00:00Z", "type": "turn_context",
             "payload": {"turn_id": "1", "model": "gpt-reserve"}},
            self.token_count({"used_percent": 29, "window_minutes": 10080,
                              "resets_at": 1_789_800_000},
                             stamp="2026-09-11T11:00:00Z", plan="plus"),
        ])
        os.utime(second, (2_000_000, 2_000_000))
        mcpbar_codex.fetch_codex_limits()
        with open(mcpbar_codex.CODEX_LIMITS) as fh:
            written = json.load(fh)
        self.assertEqual([(w["pool"], w["kind"], w["used_percentage"]) for w in written["windows"]],
                         [("codex", "primary", 97), ("codex", "secondary", 15),
                          ("reserve", "primary", 29)])
        # Артефакт для swift-стороны шва: model-проверка парсит ровно этот файл и обязана
        # увидеть в нём три окна — два обычных и резервное.
        repo = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        seam_dir = os.path.join(repo, "build", "seam")
        os.makedirs(seam_dir, exist_ok=True)
        shutil.copyfile(mcpbar_codex.CODEX_LIMITS,
                        os.path.join(seam_dir, "codex-limits-pools.json"))


class CodexRPC(unittest.TestCase):
    def run_server(self, body, method="account/rateLimits/read", **options):
        with tempfile.TemporaryDirectory() as directory:
            binary = os.path.join(directory, "codex")
            with open(binary, "w") as fh:
                fh.write("#!/usr/bin/python3\nimport json, os, select, sys, time\n" + body)
            os.chmod(binary, 0o700)
            with mock.patch.object(mcpbar_codex, "find_codex", return_value=binary):
                return mcpbar_codex.codex_rpc(method, **options)

    def test_limits_launch_is_read_only_but_configuration_remains_writable(self):
        body = '''
json.loads(sys.stdin.readline())
print(json.dumps({"id": 1, "result": {}}), flush=True)
json.loads(sys.stdin.readline())
request = json.loads(sys.stdin.readline())
print(json.dumps({"id": 2, "result": {"args": sys.argv[1:]}}), flush=True)
'''
        for read_only, method in ((True, "account/rateLimits/read"), (False, "config/batchWrite")):
            with self.subTest(method=method):
                result, error = self.run_server(body, method, timeout=5, read_only=read_only)
                self.assertIsNone(error)
                self.assertEqual(result["args"], ["-c", 'approval_policy="never"', "-c",
                                                  "features.plugins=false", "-s", "read-only",
                                                  "-a", "never", "app-server"] if read_only else ["app-server"])

    def test_timeout_does_not_wait_for_descendant_holding_stdout(self):
        with tempfile.TemporaryDirectory() as directory:
            pid_file = os.path.join(directory, "child.pid")
            body = f'''
child = os.fork()
if child == 0:
    time.sleep(5)
    os._exit(0)
with open({pid_file!r}, "w") as fh:
    fh.write(str(child))
time.sleep(10)
'''
            started = time.monotonic()
            try:
                result, error = self.run_server(body, timeout=1.5, read_only=True)
                elapsed = time.monotonic() - started
                self.assertEqual((result, error), (None, "timeout"))
                self.assertLess(elapsed, 3.5)
            finally:
                if os.path.exists(pid_file):
                    with open(pid_file) as fh:
                        child = int(fh.read())
                    try:
                        os.kill(child, 9)
                    except ProcessLookupError:
                        pass

    def test_transport_errors_are_bounded_and_safe(self):
        cases = [
            ("sys.exit(0)\n", "connection_closed"),
            ("time.sleep(5)\n", "timeout"),
            ('print(json.dumps({"id": 1, "error": {"message": "sensitive response"}}), flush=True)\n', "rpc_error"),
            ('print(json.dumps({"id": 1, "result": []}), flush=True)\n', "invalid_reply"),
        ]
        real_popen, processes = subprocess.Popen, []

        def start(*args, **kwargs):
            process = real_popen(*args, **kwargs)
            processes.append(process)
            return process

        for body, expected in cases:
            with self.subTest(expected=expected), mock.patch.object(subprocess, "Popen", side_effect=start):
                started = time.monotonic()
                # Only the timeout case should race the fixture's Python startup.
                wait = 1 if expected == "timeout" else 5
                result, error = self.run_server(body, timeout=wait, read_only=True)
                self.assertIsNone(result)
                self.assertEqual(error, expected)
                self.assertLess(time.monotonic() - started, wait + 2)
                self.assertIsNotNone(processes[-1].poll())
        with mock.patch.object(mcpbar_codex, "find_codex", return_value=""):
            self.assertEqual(mcpbar_codex.codex_rpc("account/rateLimits/read", read_only=True),
                             (None, "not_installed"))

    def test_handshake_waits_for_initialize_and_sends_initialized(self):
        result, error = self.run_server('''
first = json.loads(sys.stdin.readline())
if first["method"] != "initialize" or select.select([sys.stdin], [], [], 0.1)[0]:
    print(json.dumps({"id": 2, "error": {"message": "request before initialize response"}}), flush=True)
    sys.exit(0)
print(json.dumps({"id": 1, "result": {}}), flush=True)
notification = json.loads(sys.stdin.readline())
request = json.loads(sys.stdin.readline())
if notification.get("method") != "initialized" or "id" in notification:
    print(json.dumps({"id": 2, "error": {"message": "missing initialized"}}), flush=True)
else:
    print(json.dumps({"method": "notice", "params": {}}), flush=True)
    print(json.dumps({"id": 2, "result": {"method": request["method"], "args": sys.argv[1:]}}), flush=True)
''', timeout=5)
        self.assertIsNone(error)
        self.assertEqual(result, {"method": "account/rateLimits/read", "args": ["app-server"]})

    def test_categories_name_failures_without_a_read_only_launch(self):
        """Погашение сброса — запись, read-only ему не положен, но исход оно пишет в файл, куда
        фразам для человека нельзя. Прежним вызовам без `categories` фразы остаются."""
        echo = '''
hello = json.loads(sys.stdin.readline())
print(json.dumps({"id": 1, "result": {}}), flush=True)
json.loads(sys.stdin.readline())
request = json.loads(sys.stdin.readline())
print(json.dumps({"id": 2, "result": {"args": sys.argv[1:], "hello": hello["params"],
                                      "params": request["params"]}}), flush=True)
'''
        # Срок с запасом на старт подставного python: на загруженной машине секунды не хватает.
        result, error = self.run_server(echo, "account/rateLimitResetCredit/consume",
                                        params={"idempotencyKey": "k"}, timeout=10, categories=True,
                                        capabilities={"experimentalApi": True})
        self.assertIsNone(error)
        self.assertEqual(result["args"], ["app-server"])
        self.assertEqual(result["hello"]["capabilities"], {"experimentalApi": True})
        self.assertEqual(result["params"], {"idempotencyKey": "k"})
        result, _ = self.run_server(echo, "config/batchWrite", timeout=10)
        self.assertNotIn("capabilities", result["hello"])
        cases = (("time.sleep(5)\n", "timeout", mcpbar.t("codex.timeout")),
                 ('print(json.dumps({"id": 1, "result": []}), flush=True)\n', "invalid_reply",
                  mcpbar.t("codex.badreply")),
                 ('print(json.dumps({"id": 1, "error": {"message": "sensitive"}}), flush=True)\n',
                  "rpc_error", "rpc_error"),
                 ("sys.exit(0)\n", "connection_closed", "connection_closed"))
        for body, category, sentence in cases:
            # Запас на старт подставного python: полный срок ждёт только случай с таймаутом.
            wait = 1 if category == "timeout" else 5
            with self.subTest(category=category):
                self.assertEqual(self.run_server(body, timeout=wait, categories=True), (None, category))
                self.assertEqual(self.run_server(body, timeout=wait), (None, sentence))
        with mock.patch.object(mcpbar_codex, "find_codex", return_value=""):
            self.assertEqual(mcpbar_codex.codex_rpc("x", categories=True), (None, "not_installed"))
            self.assertEqual(mcpbar_codex.codex_rpc("x"), (None, mcpbar.t("codex.nobinary")))


class CodexAttention(unittest.TestCase):
    thread_id = "00000000-0000-7000-8000-000000000001"
    root_id = "00000000-0000-7000-8000-000000000002"

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="acb-att-", dir="/tmp")
        self.root = os.path.join(self.directory.name, "control-bar")
        self.codex = os.path.join(self.directory.name, "cx")
        self.socket_path = os.path.join(self.codex, "app-server-control", "app-server-control.sock")
        self.output = os.path.join(self.root, "codex", "attention.json")
        self.patches = [mock.patch.object(mcpbar, "ROOT", self.root),
                        mock.patch.object(mcpbar_codex, "CODEX", self.codex)]
        for patch in self.patches:
            patch.start()
        self.requests = []
        self.errors = []
        self.listener = None
        self.server = None
        self.state(self.thread_id)

    def tearDown(self):
        if self.listener:
            self.listener.close()
        if self.server:
            self.server.join(3)
        for patch in reversed(self.patches):
            patch.stop()
        self.directory.cleanup()

    def state(self, thread_id, **extra):
        record = {"provider": "codex", "sessionId": thread_id, "pid": os.getpid(),
                  "turn_id": "turn-one", "state": "thinking", "started": True}
        record.update(extra)
        mcpbar.write_json(os.path.join(self.root, "codex", "state.d", thread_id + ".json"), record)

    def daemon(self, statuses=None, mode="normal"):
        os.makedirs(os.path.dirname(self.socket_path), mode=0o700, exist_ok=True)
        listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        listener.bind(self.socket_path)
        os.chmod(self.socket_path, 0o600)
        listener.listen(1)
        listener.settimeout(3)
        self.listener = listener

        def serve():
            try:
                connection, _ = listener.accept()
                with connection:
                    connection.settimeout(3)

                    def exact(count):
                        value = bytearray()
                        while len(value) < count:
                            chunk = connection.recv(count - len(value))
                            if not chunk:
                                raise EOFError()
                            value.extend(chunk)
                        return bytes(value)

                    def read_frame():
                        first, second = exact(2)
                        self.assertEqual(first, 0x81)
                        self.assertTrue(second & 128)
                        count = second & 127
                        if count == 126:
                            count = struct.unpack("!H", exact(2))[0]
                        elif count == 127:
                            count = struct.unpack("!Q", exact(8))[0]
                        mask, payload = exact(4), exact(count)
                        return json.loads(bytes(value ^ mask[index % 4]
                                                for index, value in enumerate(payload)))

                    def frame(payload, opcode=1, final=True):
                        header = bytes([(128 if final else 0) | opcode])
                        count = len(payload)
                        header += bytes([count]) if count < 126 else bytes([126]) + struct.pack("!H", count)
                        connection.sendall(header + payload)

                    header = bytearray()
                    while not header.endswith(b"\r\n\r\n"):
                        header.extend(exact(1))
                    if mode == "hang":
                        time.sleep(1.8)
                        return
                    key = next(line.split(b":", 1)[1].strip() for line in header.split(b"\r\n")
                               if line.lower().startswith(b"sec-websocket-key:"))
                    accepted = base64.b64encode(hashlib.sha1(key + b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11").digest())
                    if mode == "bad-handshake":
                        accepted = b"invalid"
                    connection.sendall(b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n"
                                       b"Connection: Upgrade\r\nSec-WebSocket-Accept: " + accepted + b"\r\n\r\n")
                    if mode == "bad-handshake":
                        return
                    while True:
                        request = read_frame()
                        self.requests.append(request)
                        if request["method"] == "initialized":
                            continue
                        if request["method"] == "initialize":
                            result = {"userAgent": "synthetic-daemon"}
                        else:
                            self.assertEqual(request["method"], "thread/read")
                            self.assertEqual(request["params"].get("includeTurns"), False)
                            thread_id = request["params"]["threadId"]
                            status = (statuses or {}).get(thread_id, {"type": "active", "activeFlags": ["waitingOnApproval"]})
                            if mode == "oversized":
                                connection.sendall(b"\x81\x7f" + struct.pack("!Q", 2 ** 30))
                                return
                            if mode == "notifications":
                                frame(json.dumps({"id": 700, "method": "item/commandExecution/requestApproval",
                                                  "params": {"command": "synthetic-private-command"}}).encode())
                            result = {"thread": {"id": thread_id, "status": status,
                                                 "preview": "synthetic-private-text", "turns": ["private"]}}
                        if mode == "slow-rpc":
                            time.sleep(0.8)
                        if mode == "rpc-error":
                            frame(json.dumps({"id": request["id"], "error": {"code": -1,
                                              "message": "synthetic-private-message"}}).encode())
                            return
                        payload = json.dumps({"id": request["id"], "result": result}).encode()
                        if mode == "fragmented":
                            frame(payload[:10], final=False)
                            frame(payload[10:], opcode=0)
                        else:
                            frame(payload)
            except (EOFError, BrokenPipeError, ConnectionResetError):
                pass
            except Exception as exc:
                self.errors.append(exc)

        self.server = threading.Thread(target=serve, daemon=True)
        self.server.start()

    def poll(self):
        with mock.patch("builtins.print"), mock.patch.object(mcpbar_codex.time, "time", return_value=1_789_200_000):
            mcpbar.main(["codex-attention"])
        self.assertTrue(os.path.isfile(self.output), "codex-attention must write its own sidecar")
        with open(self.output) as stream:
            return json.load(stream)

    def test_metadata_only_sidecar_and_swift_seam(self):
        self.state(self.root_id)
        self.daemon({self.root_id: {"type": "active", "activeFlags": []}}, mode="notifications")
        record = self.poll()
        self.assertEqual(record["status"], "ok")
        self.assertEqual(record["version"], 1)
        self.assertEqual(record["sessions"], [
            {"thread_id": self.thread_id, "pid": os.getpid(), "turn_id": "turn-one",
             "awaiting_approval": True, "observed_at": 1_789_200_000},
            {"thread_id": self.root_id, "pid": os.getpid(), "turn_id": "turn-one",
             "awaiting_approval": False, "observed_at": 1_789_200_000}])
        self.assertNotIn("private", json.dumps(record))
        self.assertEqual(stat.S_IMODE(os.stat(self.output).st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(os.stat(os.path.dirname(self.output)).st_mode), 0o700)
        self.assertEqual([r["method"] for r in self.requests],
                         ["initialize", "initialized", "thread/read", "thread/read"])
        self.assertFalse(self.errors)
        seam = os.path.join(os.path.dirname(os.path.dirname(__file__)), "build", "evidence",
                            "command-approval", "python-attention.json")
        mcpbar.write_json(seam, record, mode=0o600)

    def test_fragmented_reply(self):
        self.daemon(mode="fragmented")
        self.assertTrue(self.poll()["sessions"][0]["awaiting_approval"])

    def test_auto_review_does_not_wait(self):
        self.daemon({self.thread_id: {"type": "active", "activeFlags": []}})
        self.assertFalse(self.poll()["sessions"][0]["awaiting_approval"])

    def test_resolved_allow_deny_and_abort_clear_overlay(self):
        for label, status in (("allow", {"type": "active", "activeFlags": []}),
                              ("deny", {"type": "active", "activeFlags": []}),
                              ("abort", {"type": "idle"})):
            with self.subTest(label=label):
                self.daemon({self.thread_id: status})
                self.assertFalse(self.poll()["sessions"][0]["awaiting_approval"])
                self.server.join(3)
                self.listener.close()
                os.unlink(self.socket_path)

    def test_missing_transport_does_not_refresh_old_true(self):
        mcpbar.write_json(self.output, {"sessions": [{"awaiting_approval": True, "observed_at": 1}]})
        record = self.poll()
        self.assertEqual(record["status"], "unavailable")
        self.assertEqual(record["error"], "socket_unavailable")
        self.assertEqual(record["sessions"], [])

    def test_only_live_active_parent_state_files_are_read(self):
        self.state(self.root_id, state="idle", started=False)
        self.state("dead-thread", pid=2 ** 30)
        self.state("no-turn", turn_id="")
        self.state("subagent", thread_source="subagent")
        self.state("not-started", started=False)
        self.daemon()
        record = self.poll()
        self.assertEqual([s["thread_id"] for s in record["sessions"]], [self.thread_id])

    def test_handshake_and_frames_are_bounded(self):
        for mode, error in (("bad-handshake", "invalid_handshake"), ("oversized", "invalid_frame")):
            with self.subTest(mode=mode):
                self.daemon(mode=mode)
                record = self.poll()
                self.assertEqual(record["status"], "unavailable")
                self.assertEqual(record["error"], error)
                self.assertEqual(record["sessions"], [])
                self.server.join(3)
                self.listener.close()
                os.unlink(self.socket_path)

    def test_whole_poll_has_one_deadline(self):
        self.daemon(mode="hang")
        before = time.monotonic()
        record = self.poll()
        self.assertLess(time.monotonic() - before, 1.75)
        self.assertEqual(record["status"], "unavailable")
        self.assertEqual(record["error"], "timeout")

    def test_invalid_thread_status_cannot_create_attention(self):
        self.daemon({self.thread_id: {"type": "active", "activeFlags": "waitingOnApproval"}})
        record = self.poll()
        self.assertEqual(record["status"], "unavailable")
        self.assertEqual(record["error"], "invalid_status")
        self.assertEqual(record["sessions"], [])

    def test_started_parents_remain_pollable_during_raw_idle_or_done(self):
        self.state(self.thread_id, state="idle")
        self.state(self.root_id, state="done")
        self.daemon()
        record = self.poll()
        self.assertEqual(len(record["sessions"]), 2)
        self.assertTrue(all(s["awaiting_approval"] for s in record["sessions"]))

    def test_socket_symlink_is_supported(self):
        self.daemon()
        target = self.socket_path + ".real"
        os.rename(self.socket_path, target)
        os.symlink(target, self.socket_path)
        self.assertTrue(self.poll()["sessions"][0]["awaiting_approval"])

    def test_one_deadline_includes_initialize_and_thread_reads(self):
        self.daemon(mode="slow-rpc")
        before = time.monotonic()
        record = self.poll()
        self.assertLess(time.monotonic() - before, 1.75)
        self.assertEqual(record["status"], "unavailable")
        self.assertEqual(record["error"], "timeout")
        self.assertEqual(record["sessions"], [])

    def test_rpc_error_does_not_copy_private_messages(self):
        self.daemon(mode="rpc-error")
        record = self.poll()
        self.assertEqual(record["error"], "rpc_error")
        self.assertNotIn("private", json.dumps(record))

    def test_no_started_parent_does_not_connect(self):
        self.state(self.thread_id, started=False)
        self.assertEqual(self.poll(), {"version": 1, "status": "ok", "sessions": []})


class CodexHooks(unittest.TestCase):
    """Codex запускает только те хуки, которым человек дал доверие. Наши он не запускает,
    пока их не одобрили, — и тогда ни один файл сессии Codex не пишется, а вкладка Sessions
    молча пуста. Молчание неотличимо от «Codex просто не запущен», поэтому статус доверия
    спрашивается у самого Codex и доезжает до панели отдельным файлом."""

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self.saved = {k: getattr(home(k), k)
                      for k in ("CODEX", "CODEX_ROOT", "CODEX_HOOKS", "ROOT",
                                "codex_hooks_list", "codex_rpc")}
        mcpbar_codex.CODEX = os.path.join(self._dir.name, ".codex")
        self.root = os.path.join(self._dir.name, "control-bar")
        mcpbar.ROOT = self.root
        mcpbar_codex.CODEX_ROOT = os.path.join(self.root, "codex")
        mcpbar_codex.CODEX_HOOKS = os.path.join(self.root, "codex", "hooks.json")

    def tearDown(self):
        for key, value in self.saved.items():
            setattr(home(key), key, value)
        self._dir.cleanup()

    def groups(self, *hooks):
        """Форма ответа `hooks/list` — проверена живьём на codex-cli 0.154.0."""
        return [{"cwd": "/x", "hooks": list(hooks)}]

    def ours(self, trust, event="preToolUse"):
        command = ('PATH="/opt/homebrew/bin" node ' + os.path.join(self.root, "update.js")
                   + " pre --provider codex")
        return {"eventName": event, "command": command, "enabled": True, "trustStatus": trust}

    def test_считаются_только_свои_неодобренные(self):
        """Чужой неодобренный хук — не наше дело: человеку нельзя показывать подсказку про
        наши хуки из-за чужого, который он сознательно оставил без доверия."""
        alien = {"eventName": "preToolUse", "command": "/usr/local/bin/somebody-else",
                 "enabled": True, "trustStatus": "untrusted"}
        count = mcpbar_codex.codex_untrusted_ours(
            self.groups(self.ours("untrusted"), self.ours("trusted", "stop"), alien))
        self.assertEqual(count, 1)

    def test_дом_с_апострофом_и_соседний_бэкап(self):
        """Обе формы записи пути, как их пишет hooks/install.js. В доме с апострофом голого
        пути в команде нет вовсе — только экранированный, и наивный поиск подстроки дал бы
        ноль, то есть подсказку не увидел бы ровно тот, у кого путь непростой. А справа путь
        якорится: «update.js» — начало соседского «update.js.bak», и он не наш."""
        script = os.path.join(self.root, "update.js")
        quoted = "node '" + script.replace("'", "'\\''") + "' pre --provider codex"
        backup = {"eventName": "preToolUse", "command": f"node {script}.bak pre",
                  "enabled": True, "trustStatus": "untrusted"}
        mine = {"eventName": "preToolUse", "command": quoted,
                "enabled": True, "trustStatus": "untrusted"}
        self.assertEqual(mcpbar_codex.codex_untrusted_ours(self.groups(mine, backup)), 1)

    def test_выключенный_хук_не_считается(self):
        """Выключенный не запустится и с доверием — подсказка про него врала бы."""
        off = dict(self.ours("untrusted"), enabled=False)
        self.assertEqual(mcpbar_codex.codex_untrusted_ours(self.groups(off)), 0)

    def test_неожиданная_форма_это_ноль_а_не_падение(self):
        self.assertEqual(mcpbar_codex.codex_untrusted_ours(None), 0)
        self.assertEqual(mcpbar_codex.codex_untrusted_ours([{"hooks": "нет"}]), 0)
        self.assertEqual(mcpbar_codex.codex_untrusted_ours([{"hooks": [{"command": None}]}]), 0)

    def test_файл_пишется_только_владельцу(self):
        """В нём ничего секретного, но каталог общий для staff, и режим здесь тот же, что
        у соседних файлов состояния — одно правило на весь каталог."""
        os.makedirs(mcpbar_codex.CODEX, exist_ok=True)
        mcpbar_codex.codex_hooks_list = lambda: (self.groups(self.ours("untrusted")), None)
        mcpbar_codex.fetch_codex_hooks()
        with open(mcpbar_codex.CODEX_HOOKS) as fh:
            written = json.load(fh)
        self.assertEqual(written["untrusted"], 1)
        self.assertEqual(stat.S_IMODE(os.stat(mcpbar_codex.CODEX_HOOKS).st_mode), 0o600)
        repo = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        seam_dir = os.path.join(repo, "build", "seam")
        os.makedirs(seam_dir, exist_ok=True)
        shutil.copyfile(mcpbar_codex.CODEX_HOOKS, os.path.join(seam_dir, "codex-hooks.json"))

    def test_без_codex_ничего_не_пишется(self):
        self.assertIn("~/.codex", mcpbar_codex.fetch_codex_hooks())
        self.assertFalse(os.path.exists(mcpbar_codex.CODEX_HOOKS))

    def test_молчание_app_server_не_гасит_прошлый_ответ(self):
        """Отказ app-server — это «не знаю», а не «всё одобрено»: перезаписать ноль поверх
        честной восьмёрки значит убрать подсказку ровно тогда, когда она нужна."""
        os.makedirs(mcpbar_codex.CODEX, exist_ok=True)
        mcpbar_codex.codex_hooks_list = lambda: (self.groups(self.ours("untrusted")), None)
        mcpbar_codex.fetch_codex_hooks()
        mcpbar_codex.codex_hooks_list = lambda: ([], "app-server timed out")
        with self.assertRaisesRegex(mcpbar.Refused, "app-server timed out"):
            mcpbar_codex.fetch_codex_hooks()
        with open(mcpbar_codex.CODEX_HOOKS) as fh:
            self.assertEqual(json.load(fh)["untrusted"], 1)

    def test_в_файле_ещё_и_сколько_наших_хуков_codex_вообще_видит(self):
        """Ноль без доверия значил сразу два ответа: «все одобрены» и «наших хуков у Codex нет
        вовсе» — и Settings рисовал галочку «Hooks approved» там, где хуки не установлены.
        Считаются все свои, которые Codex перечислил: и одобренные, и выключенные."""
        os.makedirs(mcpbar_codex.CODEX, exist_ok=True)
        off = dict(self.ours("untrusted", "sessionEnd"), enabled=False)
        alien = {"eventName": "preToolUse", "command": "/usr/local/bin/somebody-else",
                 "enabled": True, "trustStatus": "untrusted"}
        mcpbar_codex.codex_hooks_list = lambda: (self.groups(self.ours("trusted"), off, alien), None)
        mcpbar_codex.fetch_codex_hooks()
        with open(mcpbar_codex.CODEX_HOOKS) as fh:
            written = json.load(fh)
        self.assertEqual((written["untrusted"], written["ours"]), (0, 2))

        mcpbar_codex.codex_hooks_list = lambda: (self.groups(alien), None)
        mcpbar_codex.fetch_codex_hooks()
        with open(mcpbar_codex.CODEX_HOOKS) as fh:
            written = json.load(fh)
        self.assertEqual((written["untrusted"], written["ours"]), (0, 0))

    def command(self, *argv):
        import contextlib
        import io

        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = mcpbar.main(["codex-hooks", *argv])
        return code, out.getvalue(), err.getvalue()

    def test_молчание_app_server_это_ненулевой_код_и_причина_в_stderr(self):
        """Ошибка печаталась в stdout с кодом 0. Приложение stdout не читает, а stderr пишет в
        лог только при ненулевом выходе — нажатие Approve при неответившем Codex не оставляло
        следа нигде."""
        os.makedirs(mcpbar_codex.CODEX, exist_ok=True)
        mcpbar_codex.codex_hooks_list = lambda: ([], "app-server timed out")
        for argv in ((), ("approve",)):
            code, out, err = self.command(*argv)
            self.assertEqual(code, 2, argv)
            self.assertIn("app-server timed out", err, argv)
            self.assertEqual(out, "", argv)
        self.assertFalse(os.path.exists(mcpbar_codex.CODEX_HOOKS))

    def test_отказ_записи_доверия_это_ненулевой_код(self):
        os.makedirs(mcpbar_codex.CODEX, exist_ok=True)
        waiting = dict(self.ours("untrusted"), key="k", currentHash="sha256:aa")
        self.fake_app_server(self.groups(waiting), self.groups(waiting),
                             write_error="config is locked")
        code, _, err = self.command("approve")
        self.assertEqual(code, 2)
        self.assertIn("config is locked", err)

    def test_ответ_codex_это_ноль(self):
        os.makedirs(mcpbar_codex.CODEX, exist_ok=True)
        done = dict(self.ours("trusted"), key="k", currentHash="sha256:aa")
        self.fake_app_server(self.groups(done), self.groups(done))
        for argv in ((), ("approve",)):
            code, _, err = self.command(*argv)
            self.assertEqual((code, err), (0, ""), argv)

    def test_изменённый_после_одобрения_тоже_ждёт(self):
        """`modified` — хук, одобренный раньше, чья команда с тех пор поменялась: так бывает
        после обновления приложения. Codex снова его пропускает, и «одобрено» про него — неправда."""
        self.assertEqual(mcpbar_codex.codex_untrusted_ours(self.groups(self.ours("modified"))), 1)

    def fake_app_server(self, before, after, write_error=None):
        """Подмена app-server: `hooks/list` отвечает `before`, а после записи доверия — `after`."""
        calls = []

        def rpc(method, params=None, timeout=30):
            calls.append((method, params))
            if method == "config/batchWrite":
                return (None, write_error) if write_error else ({}, None)
            wrote = any(m == "config/batchWrite" for m, _ in calls)
            return {"data": after if wrote else before}, None

        mcpbar_codex.codex_rpc = rpc
        return calls

    def test_одобрение_пишет_хеш_codex_только_своим_ждущим(self):
        """Хеш берётся из ответа Codex, а не считается нами, и пишется тем же `config/batchWrite`
        в `hooks.state`, что шлёт кнопка доверия в самом Codex. Чужой хук, уже одобренный и
        выключенный — не трогаются: одобряется ровно то, о чём была кнопка."""
        os.makedirs(mcpbar_codex.CODEX, exist_ok=True)
        waiting = dict(self.ours("untrusted"), key="hooks.json:pre_tool_use:0:0",
                       currentHash="sha256:aa")
        changed = dict(self.ours("modified", "stop"), key="hooks.json:stop:0:0",
                       currentHash="sha256:bb")
        done = dict(self.ours("trusted", "sessionStart"), key="k3", currentHash="sha256:cc")
        off = dict(self.ours("untrusted", "sessionEnd"), enabled=False, key="k4",
                   currentHash="sha256:dd")
        alien = {"eventName": "preToolUse", "command": "/usr/local/bin/somebody-else",
                 "enabled": True, "trustStatus": "untrusted", "key": "k5",
                 "currentHash": "sha256:ee"}
        calls = self.fake_app_server(
            self.groups(waiting, changed, done, off, alien),
            self.groups(dict(waiting, trustStatus="trusted"), dict(changed, trustStatus="trusted"),
                        done, off, alien))
        mcpbar_codex.approve_codex_hooks()
        writes = [params for method, params in calls if method == "config/batchWrite"]
        self.assertEqual(writes, [{"edits": [{"keyPath": "hooks.state", "value": {
            "hooks.json:pre_tool_use:0:0": {"trusted_hash": "sha256:aa"},
            "hooks.json:stop:0:0": {"trusted_hash": "sha256:bb"},
        }, "mergeStrategy": "upsert"}]}])
        with open(mcpbar_codex.CODEX_HOOKS) as fh:
            self.assertEqual(json.load(fh)["untrusted"], 0,
                             "счёт — это новый ответ Codex после записи, а не наша догадка")

    def test_нечего_одобрять_конфиг_не_трогаем(self):
        """Запись меняет mtime config.toml, а по нему приложение решает спросить Codex снова —
        пустая запись на каждый клик заставляла бы спрашивать впустую."""
        os.makedirs(mcpbar_codex.CODEX, exist_ok=True)
        done = dict(self.ours("trusted"), key="k", currentHash="sha256:aa")
        calls = self.fake_app_server(self.groups(done), self.groups(done))
        mcpbar_codex.approve_codex_hooks()
        self.assertNotIn("config/batchWrite", [method for method, _ in calls])

    def test_отказ_записи_не_выдаётся_за_одобрение(self):
        os.makedirs(mcpbar_codex.CODEX, exist_ok=True)
        waiting = dict(self.ours("untrusted"), key="k", currentHash="sha256:aa")
        self.fake_app_server(self.groups(waiting),
                             self.groups(dict(waiting, trustStatus="trusted")),
                             write_error="config is locked")
        with self.assertRaisesRegex(mcpbar.Refused, "config is locked"):
            mcpbar_codex.approve_codex_hooks()
        self.assertFalse(os.path.exists(mcpbar_codex.CODEX_HOOKS))


class FindCodex(unittest.TestCase):
    """С поиска бинаря начинается любой вопрос к Codex: серверы, хуки, доверие. Приложение
    запускает скрипт без PATH из шелла пользователя, а Codex, поставленный десктопным
    приложением, лежит только внутри этого приложения."""

    def test_codex_из_десктопного_приложения(self):
        inside = "/Applications/ChatGPT.app/Contents/Resources/codex"
        with mock.patch("os.path.exists", lambda path: path == inside), \
                mock.patch.dict(os.environ, {"PATH": ""}):
            self.assertEqual(mcpbar_codex.find_codex(), inside)

    def test_нигде_нет_это_пустая_строка_а_не_падение(self):
        with mock.patch("os.path.exists", lambda path: False), \
                mock.patch.dict(os.environ, {"PATH": ""}):
            self.assertEqual(mcpbar_codex.find_codex(), "")


class FindClaude(unittest.TestCase):
    """Приложение запускает скрипт с коротким PATH, а Claude Code из npm лежит в папках nvm или
    в своём глобальном префиксе."""

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self.addCleanup(self._dir.cleanup)
        self.home = self._dir.name
        real = os.access
        # Claude этого Mac в /usr/local и /opt/homebrew тест видеть не должен.
        for patch in (mock.patch.object(mcpbar, "HOME", self.home),
                      mock.patch("os.access", lambda p, m: p.startswith(self.home) and real(p, m)),
                      mock.patch.dict(os.environ, {"PATH": "/usr/bin:/bin"})):
            patch.start()
            self.addCleanup(patch.stop)

    def install(self, *parts):
        path = os.path.join(self.home, *parts, "claude")
        os.makedirs(os.path.dirname(path))
        with open(path, "w") as fh:
            fh.write("#!/usr/bin/env node\n")
        os.chmod(path, 0o755)
        return path

    def test_самая_новая_версия_nvm_и_node_рядом_в_PATH(self):
        self.install(".nvm", "versions", "node", "v9.11.2", "bin")
        newest = self.install(".nvm", "versions", "node", "v20.19.0", "bin")
        self.assertEqual(mcpbar.find_claude(), newest)
        self.assertEqual(os.environ["PATH"].split(":"), [
            "/usr/bin", "/bin", os.path.dirname(newest), "/opt/homebrew/bin", "/usr/local/bin"])

    def test_глобальная_папка_npm(self):
        path = self.install(".npm-global", "bin")
        self.assertEqual(mcpbar.find_claude(), path)


class CodexMCP(unittest.TestCase):
    """Серверы MCP Codex читаются двумя командами самого Codex и пишутся в форме mcp.json.

    Форму отдаёт чужой бинарь, а переключатели правят чужой config.toml — оба места
    проверены на codex-cli 0.154.0 живьём. Каждый случай ниже — форма, на которой
    наивный разбор либо терял сервер, либо показывал чужое число.
    """

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self.saved = {k: getattr(home(k), k) for k in ("CODEX", "CODEX_ROOT", "CODEX_MCP", "ROOT")}
        mcpbar_codex.CODEX = os.path.join(self._dir.name, ".codex")
        self.root = os.path.join(self._dir.name, "control-bar")
        mcpbar.ROOT = self.root
        mcpbar_codex.CODEX_ROOT = os.path.join(self.root, "codex")
        mcpbar_codex.CODEX_MCP = os.path.join(self.root, "codex", "mcp.json")
        os.makedirs(mcpbar_codex.CODEX, exist_ok=True)

    def tearDown(self):
        for key, value in self.saved.items():
            setattr(home(key), key, value)
        self._dir.cleanup()

    # `codex mcp list --json` — проверено живьём: выключенные серверы в списке ЕСТЬ, в отличие
    # от `claude mcp list`, поэтому досинтезировать их из прошлого состояния не нужно.
    LISTED = [
        {"name": "wiki", "enabled": True, "disabled_reason": None,
         "transport": {"type": "stdio", "command": "/usr/local/bin/ya",
                       "args": ["tool", "mcp", "connect"], "env": None},
         "auth_status": "unsupported"},
        {"name": "off-one", "enabled": False, "disabled_reason": None,
         "transport": {"type": "stdio", "command": "/bin/echo", "args": []},
         "auth_status": "unsupported"},
        {"name": "needs-login", "enabled": True, "disabled_reason": None,
         "transport": {"type": "streamable_http", "url": "https://example.test/mcp"},
         "auth_status": "unauthorized"},
    ]

    # `mcpServerStatus/list` через app-server — тоже проверено живьём: camelCase, полные схемы
    # инструментов, и pluginId у серверов, приехавших с плагином Codex.
    STATUS = {
        "wiki": {"runtimeStatus": "ready", "pluginId": None, "toolsError": None,
                 "authStatus": "unsupported", "tools": {
                     "Read": {"name": "Read", "description": "Read a page",
                              "inputSchema": {"type": "object",
                                              "properties": {"slug": {"type": "string",
                                                                      "description": "page slug"}},
                                              "required": ["slug"]}},
                     "Delete": {"name": "Delete", "description": "Delete a page",
                                "inputSchema": {"type": "object", "properties": {}}}}},
        "off-one": {"runtimeStatus": None, "pluginId": None, "toolsError": None,
                    "authStatus": "unsupported", "tools": {}},
    }

    def write_get(self, name, enabled_tools=None, disabled_tools=None):
        """Ответ `codex mcp get <name> --json` — списки allow/deny живут только здесь."""
        self.gets = getattr(self, "gets", {})
        self.gets[name] = {"name": name, "enabled_tools": enabled_tools,
                           "disabled_tools": disabled_tools}

    def refresh(self, listed=None, status=None, list_error=None, status_error=None):
        """Подменяем ровно те функции, что ходят в чужой бинарь; сборка карты — настоящая."""
        self.gets = getattr(self, "gets", {})
        patched = {
            "codex_mcp_list": lambda: (listed if listed is not None else self.LISTED, list_error),
            "codex_mcp_get": lambda name: self.gets.get(name, {}),
            "codex_server_status": lambda: (
                (status if status is not None else self.STATUS), status_error),
        }
        saved = {k: getattr(home(k), k) for k in patched}
        for key, value in patched.items():
            setattr(home(key), key, value)
        try:
            return mcpbar_codex.refresh_codex_mcp()
        finally:
            for key, value in saved.items():
                setattr(home(key), key, value)

    def servers(self):
        with open(mcpbar_codex.CODEX_MCP) as fh:
            data = json.load(fh)
        return {s["name"]: s for s in data["servers"]}, data

    def test_вторая_проверка_при_занятом_замке_не_поднимает_серверы(self):
        """Проверку Codex зовут и таймер приложения, и переключатель сервера после записи.
        Вторая, пока идёт первая, — это дважды поднятые серверы пользователя: она обязана
        никого не спрашивать и оставить файл как есть (замок держит другой дескриптор —
        семантика та же, что у другого процесса)."""
        import fcntl

        mcpbar_codex.secure_codex_root()
        mcpbar.write_json(mcpbar_codex.CODEX_MCP, {"checked_at": 42, "servers": []})
        asked = []
        holder = open(os.path.join(mcpbar_codex.CODEX_ROOT, "refresh.lock"), "w")
        fcntl.flock(holder, fcntl.LOCK_EX)
        try:
            with mock.patch.object(mcpbar_codex, "codex_mcp_list",
                                   side_effect=lambda: asked.append("list") or ([], None)):
                answer = mcpbar_codex.refresh_codex_mcp()
        finally:
            holder.close()
        self.assertEqual(asked, [])
        self.assertEqual(answer, mcpbar.t("check.running"))
        self.assertEqual(self.servers()[1]["checked_at"], 42)

    def test_свободный_замок_отпускается_после_проверки(self):
        self.refresh()
        os.remove(mcpbar_codex.CODEX_MCP)
        self.refresh()
        self.assertIn("wiki", self.servers()[0], "замок не отпущен — вторая проверка не прошла")

    def test_сервер_пишется_в_той_же_форме_что_у_claude(self):
        """MCPModel читает оба файла ОДНИМ парсером — значит ключи обязаны совпадать."""
        self.refresh()
        servers, data = self.servers()
        wiki = servers["wiki"]
        self.assertEqual(wiki["state"], "ok")
        self.assertEqual(wiki["provider"], "codex")
        self.assertEqual(wiki["source"], "codex")
        self.assertEqual(wiki["disabled"], False)
        self.assertEqual(wiki["toolNames"], ["Delete", "Read"])
        self.assertEqual(wiki["tools"], 2)
        self.assertEqual(wiki["toolDocs"]["Read"], "Read a page")
        self.assertEqual(wiki["toolParams"]["Read"],
                         [{"name": "slug", "type": "string", "required": True,
                           "description": "page slug"}])
        self.assertEqual(wiki["deniedTools"], [])
        # Префикс инструментов у Codex тот же mcp__<server>__<tool>, что у Claude, — значит
        # и правило, и подпись в панели совпадают без второй ветки.
        self.assertEqual(wiki["toolPrefix"], "wiki")
        self.assertIn("checked_at", data)

    def test_выключенный_сервер_остаётся_в_списке(self):
        """У Codex он приходит из `mcp list` сам — но обязан читаться как off, а не как рабочий."""
        self.refresh()
        servers, _ = self.servers()
        self.assertEqual(servers["off-one"]["state"], "off")
        self.assertEqual(servers["off-one"]["disabled"], True)

    def test_сломанный_сервер_говорит_почему(self):
        """Текст ошибки от самого сервера — единственное, что объясняет красную строку.

        Тройное условие на этом месте его теряло: тернарник в питоне связывается слабее `or`,
        и проверка ключа перевода съедала ветку с настоящим сообщением. Подсказка у сломанного
        сервера оставалась пустой — то есть пустой ровно там, где нужна причина.
        """
        self.refresh(status={"wiki": {"runtimeStatus": "error", "tools": {},
                                      "toolsError": "spawn ya ENOENT", "pluginId": None}})
        servers, _ = self.servers()
        self.assertEqual(servers["wiki"]["state"], "failed")
        self.assertEqual(servers["wiki"]["status"], "spawn ya ENOENT")
        # А у выключенного и живого сервера подсказка не выдумывается.
        self.assertEqual(servers["off-one"]["status"], "disabled")
        self.assertEqual(mcpbar_codex.codex_status_text("x", "ok", {}), "")

    def test_у_выключенного_сервера_число_инструментов_неизвестно(self):
        """app-server не поднимал его, значит пустой набор — это «не знаем», а не «их нет»."""
        self.refresh()
        servers, _ = self.servers()
        self.assertIsNone(servers["off-one"]["tools"])
        self.assertEqual(servers["off-one"]["toolNames"], [])

    def test_сервер_без_авторизации_просит_логин_а_не_показывает_ноль(self):
        """Иначе OAuth-сервер читается как «сломан» и человек лезет искать несуществующий сбой."""
        self.refresh()
        servers, _ = self.servers()
        self.assertEqual(servers["needs-login"]["state"], "auth")
        self.assertIn("codex mcp login", servers["needs-login"]["status"])

    def test_запрещённый_инструмент_читается_выключенным(self):
        """disabled_tools — это deny-список Codex; панель рисует по нему снятый переключатель."""
        self.write_get("wiki", disabled_tools=["Delete"])
        self.refresh()
        servers, _ = self.servers()
        self.assertEqual(servers["wiki"]["deniedTools"], ["Delete"])

    def test_allow_список_запрещает_всё_остальное(self):
        """enabled_tools — это allow-список: инструмента нет в нём, значит он выключен."""
        self.write_get("wiki", enabled_tools=["Read"])
        self.refresh()
        servers, _ = self.servers()
        self.assertEqual(servers["wiki"]["deniedTools"], ["Delete"])

    def test_app_server_молчит_но_серверы_всё_равно_видны(self):
        """Поднять app-server — секунды и запуск всех серверов; отказ не должен опустошать вкладку."""
        self.refresh(status={}, status_error="app-server timed out")
        servers, data = self.servers()
        self.assertEqual(sorted(servers), ["needs-login", "off-one", "wiki"])
        self.assertIsNone(servers["wiki"]["tools"], "число инструментов неизвестно, а не ноль")
        self.assertEqual(servers["wiki"]["toolNames"], [])
        self.assertEqual(data["error"], "app-server timed out")

    def test_неожиданная_форма_не_уносит_соседей(self):
        """Одна испорченная запись в чужом JSON не должна прятать остальные серверы."""
        self.refresh(listed=[{"name": "fine", "enabled": True,
                              "transport": {"type": "stdio", "command": "/bin/echo"}},
                             {"nope": True}, "строка вместо объекта", None,
                             {"name": "", "enabled": True}])
        servers, _ = self.servers()
        self.assertEqual(list(servers), ["fine"])

    def test_нет_codex_ничего_не_пишем(self):
        """На машине без Codex файл не должен появляться вовсе — иначе вкладка покажет пустую группу."""
        shutil.rmtree(mcpbar_codex.CODEX)
        message = self.refresh()
        self.assertFalse(os.path.exists(mcpbar_codex.CODEX_MCP))
        self.assertIn("codex", message.lower())

    def test_файл_пишется_только_владельцу(self):
        """Имена серверов и команды их запуска — не для чужих учёток на той же машине."""
        self.refresh()
        self.assertEqual(stat.S_IMODE(os.stat(mcpbar_codex.CODEX_MCP).st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(os.stat(mcpbar_codex.CODEX_ROOT).st_mode), 0o700)
        self.assertEqual(stat.S_IMODE(os.stat(mcpbar.ROOT).st_mode), 0o700)

    def test_ключ_записи_у_плагинного_сервера_другой(self):
        """Сервер из плагина Codex живёт в своей таблице; запись по общему пути его не выключит."""
        self.assertEqual(mcpbar_codex.codex_key_path("wiki", None, "enabled"),
                         "mcp_servers.wiki.enabled")
        self.assertEqual(mcpbar_codex.codex_key_path("cua_repl", "openai-bundled", "disabled_tools"),
                         "plugins.openai-bundled.mcp_servers.cua_repl.disabled_tools")

    def test_переключение_инструмента_считает_новый_deny_список(self):
        """Пишем весь массив целиком, поэтому он должен строиться из текущего, а не с нуля."""
        self.assertEqual(mcpbar_codex.codex_deny_next(["Delete"], "Read", True), ["Delete", "Read"])
        self.assertEqual(mcpbar_codex.codex_deny_next(["Delete", "Read"], "Read", False), ["Delete"])
        # Повторное выключение уже выключенного — не повод удвоить запись в чужом конфиге.
        self.assertEqual(mcpbar_codex.codex_deny_next(["Read"], "Read", True), ["Read"])
        self.assertIsNone(mcpbar_codex.codex_deny_next(["Read"], "Read", True, only_changes=True),
                          "ничего не изменилось — значит и писать нечего")

    def test_карта_серверов_переезжает_в_шов_для_swift(self):
        """Тот же шов, что у лимитов: swift разбирает файл, который написал настоящий refresh."""
        self.write_get("wiki", disabled_tools=["Delete"])
        self.refresh()
        repo = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        seam_dir = os.path.join(repo, "build", "seam")
        os.makedirs(seam_dir, exist_ok=True)
        shutil.copyfile(mcpbar_codex.CODEX_MCP, os.path.join(seam_dir, "codex-mcp.json"))



if __name__ == "__main__":
    unittest.main(verbosity=2)


class Bundle(unittest.TestCase):
    """mcpbar.py импортирует соседние модули из своего каталога. В DMG-канале скрипт живёт в
    Contents/Resources/scripts, куда build.sh копирует файлы поимённо, — забытый там модуль
    роняет каждый запуск бэкенда на ImportError, а тесты, импортирующие из scripts/, этого
    не видят."""

    def test_build_sh_кладёт_в_приложение_каждый_модуль_scripts(self):
        repo = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        with open(os.path.join(repo, "build.sh")) as fh:
            copied = [line for line in fh if line.startswith("cp ") and "Resources/scripts" in line]
        for path in glob.glob(os.path.join(repo, "scripts", "*.py")):
            name = "scripts/" + os.path.basename(path)
            self.assertTrue(any(name in line for line in copied), name + " не копируется в .app")

    def test_build_sh_кладёт_рядом_с_установщиком_всё_что_он_берёт_из_своего_каталога(self):
        """install.js и uninstall.js в DMG-канале запускаются из Contents/Resources: модуль,
        который они подключают через require("./…"), или хук, который install.js копирует
        оттуда, без строки в build.sh роняет установку агента только в собранном приложении."""
        import re
        repo = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        with open(os.path.join(repo, "build.sh")) as fh:
            line = next(l for l in fh if l.startswith("cp ") and l.rstrip().endswith('"$STAGE_APP/Contents/Resources/"'))
        copied = set(line.split()[1:-1])
        needed = set()
        for name in ("install.js", "uninstall.js"):
            with open(os.path.join(repo, "hooks", name)) as fh:
                source = fh.read()
            needed |= {"hooks/" + m + ".js" for m in re.findall(r'require\("\./([\w-]+)"\)', source)}
            needed |= {"hooks/" + m for m in re.findall(r'\["([\w-]+\.(?:py|js))",', source)}
        self.assertIn("hooks/cursor-config.js", needed)  # разбор находит хоть что-то
        self.assertEqual(needed - copied, set())


class LazyCommands(unittest.TestCase):
    """Слова `usage`, `claude-reset-credit`, `codex-reset-credit`, `antigravity-limits`,
    `grok-limits` и `opencode-limits` живут в своих модулях и грузятся только своей командой: код
    выхода модуля — единственное, что видит приложение."""

    def test_usage_hands_its_arguments_to_its_module_and_returns_its_code(self):
        calls = []
        stub = mock.Mock(command=lambda argv: calls.append(argv) or 7)
        with mock.patch.dict(sys.modules, {"mcpbar_usage": stub}):
            self.assertEqual(mcpbar.main(["usage", "--refresh"]), 7)
            self.assertEqual(mcpbar.main(["usage"]), 7)
        self.assertEqual(calls, [["--refresh"], []])

    def test_reset_credit_words_reach_their_module(self):
        calls = []
        stub = mock.Mock(command=lambda word, argv: calls.append((word, argv)) or 1)
        with mock.patch.dict(sys.modules, {"mcpbar_resets": stub}):
            self.assertEqual(mcpbar.main(["claude-reset-credit", "grant_a"]), 1)
            self.assertEqual(mcpbar.main(["codex-reset-credit"]), 1)
        self.assertEqual(calls, [("claude-reset-credit", ["grant_a"]), ("codex-reset-credit", [])])

    def test_antigravity_limits_reaches_its_module(self):
        calls = []
        stub = mock.Mock(command=lambda argv: calls.append(argv) or 7)
        with mock.patch.dict(sys.modules, {"mcpbar_antigravity": stub}):
            self.assertEqual(mcpbar.main(["antigravity-limits"]), 7)
        self.assertEqual(calls, [[]])

    def test_grok_limits_reaches_its_module(self):
        calls = []
        stub = mock.Mock(command=lambda argv: calls.append(argv) or 7)
        with mock.patch.dict(sys.modules, {"mcpbar_grok": stub}):
            self.assertEqual(mcpbar.main(["grok-limits"]), 7)
        self.assertEqual(calls, [[]])

    def test_opencode_limits_reaches_its_module(self):
        calls = []
        stub = mock.Mock(command=lambda argv: calls.append(argv) or 7)
        with mock.patch.dict(sys.modules, {"mcpbar_opencode": stub}):
            self.assertEqual(mcpbar.main(["opencode-limits"]), 7)
        self.assertEqual(calls, [[]])

    def test_new_words_are_listed_in_the_usage_text(self):
        for word in ("usage", "claude-reset-credit", "codex-reset-credit", "antigravity-limits",
                     "grok-limits", "opencode-limits"):
            self.assertRegex(mcpbar.__doc__, r"(?m)^    %s\b" % word)
