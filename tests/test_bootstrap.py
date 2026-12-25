#!/usr/bin/env python3
"""Plugin bootstrap: определение своих хуков в settings.json.

Запуск: /usr/bin/python3 -m unittest discover -s tests -v
"""

import json
import contextlib
import io
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "hooks"))

import bootstrap  # noqa: E402


def settings_with(commands):
    return {"hooks": {"Stop": [{"hooks": [
        {"type": "command", "command": c} for c in commands
    ]}]}}


class AppHooksPresent(unittest.TestCase):
    """`ROOT in command` — подстрока без границы пути: чужой каталог control-bar-extra и
    команда, всего лишь читающая файл из нашего каталога, считались нашими хуками. Пока такая
    «наша» запись жива, plugin-канал не может забрать lease — и оба канала стреляют вечно."""

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self._saved = bootstrap.SETTINGS
        bootstrap.SETTINGS = os.path.join(self._dir.name, "settings.json")

    def tearDown(self):
        bootstrap.SETTINGS = self._saved
        self._dir.cleanup()

    def write(self, data):
        with open(bootstrap.SETTINGS, "w") as fh:
            json.dump(data, fh)

    def test_настоящие_хуки_видны(self):
        for script in ("update.js", "lifecycle.js", "answer.js"):
            self.write(settings_with(
                [f"PATH=\"…\" node '{os.path.join(bootstrap.ROOT, script)}' pre"]))
            self.assertTrue(bootstrap.app_hooks_present(), script)

    def test_старое_написание_без_кавычек_видно(self):
        self.write(settings_with([f"node {os.path.join(bootstrap.ROOT, 'update.js')} pre"]))
        self.assertTrue(bootstrap.app_hooks_present())

    def test_чужой_каталог_с_нашим_префиксом_не_наш(self):
        self.write(settings_with([f"node '{bootstrap.ROOT}-extra/custom.js' pre"]))
        self.assertFalse(bootstrap.app_hooks_present())

    def test_чтение_файла_из_нашего_каталога_не_наш_хук(self):
        self.write(settings_with([f"cat '{os.path.join(bootstrap.ROOT, 'mcp.json')}'"]))
        self.assertFalse(bootstrap.app_hooks_present())

    def test_сосед_с_именем_префиксом_не_наш(self):
        """update.js — сам по себе префикс имени update.js.bak: без правой границы
        совпадение по голому написанию считало соседа нашим хуком."""
        self.write(settings_with([f"cat '{os.path.join(bootstrap.ROOT, 'update.js.bak')}'"]))
        self.assertFalse(bootstrap.app_hooks_present())

    def test_домашний_каталог_с_апострофом_виден(self):
        """install.js квотирует апостроф как '\\'': голого пути в такой команде нет вовсе.
        Без кавычной ветки детектор его не видел — и plugin забирал lease, не сняв дубли."""
        saved_root = bootstrap.ROOT
        bootstrap.ROOT = "/Volumes/O'Brien/.claude/control-bar"
        try:
            script = os.path.join(bootstrap.ROOT, "update.js")
            command = f"PATH=\"…\" node {bootstrap.shell_quoted(script)} pre"
            self.assertNotIn(script, command)  # голое написание и правда отсутствует
            self.write(settings_with([command]))
            self.assertTrue(bootstrap.app_hooks_present())
        finally:
            bootstrap.ROOT = saved_root


class QuitIntent(unittest.TestCase):
    """Явный Quit обязан пережить резюме сессии.

    SessionStart стреляет и на новую сессию, и на резюме (--resume/--continue, пробуждение,
    компакция). bootstrap.py бежит ПАРАЛЛЕЛЬНО lifecycle.js, поэтому не может полагаться на
    то, что тот уже удалил маркер: правило source→можно-ли-запускать у него своё, одинаковое
    с lifecycle. Без него приложение «возвращалось само» при открытии крышки ноутбука.
    """

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        tmp = self._dir.name
        self._saved = {k: getattr(bootstrap, k) for k in
                       ("ROOT", "QUIT_MARKER", "PATHS", "OWNER", "SETTINGS")}
        bootstrap.ROOT = tmp
        bootstrap.QUIT_MARKER = os.path.join(tmp, "quit-intent")
        bootstrap.PATHS = os.path.join(tmp, "paths.json")
        bootstrap.OWNER = os.path.join(tmp, "owner.json")
        bootstrap.SETTINGS = os.path.join(tmp, "settings.json")

    def tearDown(self):
        for k, v in self._saved.items():
            setattr(bootstrap, k, v)
        self._dir.cleanup()

    def marker(self):
        with open(bootstrap.QUIT_MARKER, "w"):
            pass

    def test_резюме_с_маркером_не_запускает(self):
        self.marker()
        self.assertFalse(bootstrap.may_launch({"source": "resume"}))
        self.assertFalse(bootstrap.may_launch({"source": "compact"}))
        self.assertFalse(bootstrap.may_launch({"source": "fork"}))

    def test_новая_сессия_запускает_даже_с_маркером(self):
        self.marker()
        self.assertTrue(bootstrap.may_launch({"source": "startup"}))
        self.assertTrue(bootstrap.may_launch({"source": "clear"}))

    def test_резюме_без_маркера_запускает(self):
        self.assertTrue(bootstrap.may_launch({"source": "resume"}))

    def test_старый_клод_без_source_запускает(self):
        """Payload без source — старый Claude Code: считать его резюме значило бы, что один
        Quit оставляет приложение лежать навсегда."""
        self.marker()
        self.assertTrue(bootstrap.may_launch({}))
        self.assertTrue(bootstrap.may_launch(None))
        self.assertTrue(bootstrap.may_launch("мусор вместо словаря"))

    def _run_main(self, payload, system_version):
        """main() целиком: заглушки на границах — бандлы, pgrep, Popen, stdin, платформа.

        sys.platform подменяется на darwin: main() на другой платформе выходит сразу, и на
        Linux-машине контрибьютора оба теста ниже проверяли бы пустоту (один падал, второй
        проходил случайно). Все пути и границы уже подменены — darwin-специфики не остаётся.
        """
        import io
        launches = []
        saved = {
            "bundle_version": bootstrap.bundle_version,
            "running": bootstrap.running,
        }
        saved_popen, saved_stdin = bootstrap.subprocess.Popen, sys.stdin
        saved_platform = sys.platform
        bootstrap.bundle_version = (
            lambda app: system_version if app == bootstrap.SYSTEM_APP
            else bootstrap.plugin_version() if app == bootstrap.USER_APP else None)
        bootstrap.running = lambda: False
        bootstrap.subprocess.Popen = lambda *a, **kw: launches.append(a[0]) or None
        sys.stdin = io.StringIO(json.dumps(payload))
        sys.platform = "darwin"
        try:
            rc = bootstrap.main()
        finally:
            for k, v in saved.items():
                setattr(bootstrap, k, v)
            bootstrap.subprocess.Popen = saved_popen
            sys.stdin = saved_stdin
            sys.platform = saved_platform
        return rc, launches

    def test_main_не_поднимает_приложение_на_резюме_после_quit(self):
        self.marker()
        # Ветка «в /Applications стоит DMG-копия» — первый из двух пусков.
        rc, launches = self._run_main({"source": "resume"}, system_version="9.9.9")
        self.assertEqual(rc, 0)
        self.assertEqual(launches, [])
        # Ветка «своя сборка актуальна» — второй пуск.
        rc, launches = self._run_main({"source": "resume"}, system_version=None)
        self.assertEqual(rc, 0)
        self.assertEqual(launches, [])

    def test_main_поднимает_на_новой_сессии_несмотря_на_маркер(self):
        self.marker()
        rc, launches = self._run_main({"source": "startup"}, system_version="9.9.9")
        self.assertEqual(rc, 0)
        self.assertEqual(len(launches), 1)


class RenamedAppInstall(unittest.TestCase):
    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self.addCleanup(self._dir.cleanup)
        root = self._dir.name
        self.system = os.path.join(root, "system", "Agent Control Bar.app")
        self.user = os.path.join(root, "user", "Agent Control Bar.app")
        self.old_system = os.path.join(root, "system", "Claude Control Bar.app")
        self.old_user = os.path.join(root, "user", "Claude Control Bar.app")
        self.stack = contextlib.ExitStack()
        self.addCleanup(self.stack.close)
        self.stack.enter_context(mock.patch.multiple(bootstrap, SYSTEM_APP=self.system, USER_APP=self.user,
                                                    ROOT=root))
        self.stack.enter_context(mock.patch.object(sys, "platform", "darwin"))
        self.stack.enter_context(mock.patch.object(sys, "stdin", io.StringIO('{"source":"startup"}')))
        for name in ("write_paths", "claim_hooks", "log_problem_once"):
            self.stack.enter_context(mock.patch.object(bootstrap, name))
        self.stack.enter_context(mock.patch.object(bootstrap, "running", return_value=False))
        self.stack.enter_context(mock.patch.object(bootstrap, "toolchain_present", return_value=False))
        self.build = self.stack.enter_context(mock.patch.object(bootstrap, "build", return_value=False))
        self.launch = self.stack.enter_context(mock.patch.object(bootstrap.subprocess, "Popen"))

    def write_bundle(self, path, bundle_id=None):
        os.makedirs(os.path.join(path, "Contents"))
        with open(os.path.join(path, "Contents", "Info.plist"), "wb") as fh:
            plistlib.dump({"CFBundleIdentifier": bundle_id or bootstrap.BUNDLE_ID,
                          "CFBundleShortVersionString": bootstrap.plugin_version()}, fh)

    def test_existing_old_system_copy_is_launched_without_building_a_second_app(self):
        self.write_bundle(self.old_system)
        self.assertEqual(bootstrap.main(), 0)
        self.build.assert_not_called()
        self.launch.assert_called_once_with(["/usr/bin/open", "-g", self.old_system],
                                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def test_existing_old_user_copy_remains_usable_without_the_toolchain(self):
        self.write_bundle(self.old_user)
        self.assertEqual(bootstrap.main(), 0)
        self.build.assert_not_called()
        self.launch.assert_called_once_with(["/usr/bin/open", "-g", self.old_user],
                                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def test_current_name_is_preferred_when_both_system_copies_exist(self):
        self.write_bundle(self.old_system)
        self.write_bundle(self.system)
        self.assertEqual(bootstrap.main(), 0)
        self.launch.assert_called_once_with(["/usr/bin/open", "-g", self.system],
                                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def test_unrelated_bundle_with_old_name_is_not_launched(self):
        self.write_bundle(self.old_system, "com.example.someone-else")
        self.assertEqual(bootstrap.main(), 0)
        self.launch.assert_not_called()

    def test_unrelated_user_bundle_is_not_overwritten_by_a_build(self):
        self.write_bundle(self.user, "com.example.someone-else")
        with mock.patch.object(bootstrap, "toolchain_present", return_value=True):
            self.assertEqual(bootstrap.main(), 0)
        self.build.assert_not_called()
        self.launch.assert_not_called()


class BuildTimeout(unittest.TestCase):
    """Затянувшаяся сборка — событие, а не трейсбек.

    subprocess.run(timeout=300) кидает TimeoutExpired, который никто не ловил: хук падал
    необработанным исключением (Claude Code показывает это как ошибку хука), а дети bash —
    swiftc/lipo/codesign — оставались жить: питон убивает только непосредственного ребёнка.
    """

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self._saved = {k: getattr(bootstrap, k) for k in ("ROOT", "PLUGIN_ROOT")}
        bootstrap.ROOT = self._dir.name
        bootstrap.PLUGIN_ROOT = self._dir.name

    def tearDown(self):
        for k, v in self._saved.items():
            setattr(bootstrap, k, v)
        self._dir.cleanup()

    def _write_build_script(self, body):
        path = os.path.join(bootstrap.PLUGIN_ROOT, "build.sh")
        with open(path, "w") as fh:
            fh.write("#!/bin/bash\n" + body)
        os.chmod(path, 0o755)

    def test_таймаут_не_роняет_хук_и_пишет_в_problems_log(self):
        """Скрипт спит дольше потолка: build() обязан вернуть False, а не кинуть."""
        self._write_build_script("sleep 30\n")
        result = bootstrap.build(os.path.join(self._dir.name, "out.app"), timeout=1)
        self.assertFalse(result)
        with open(os.path.join(bootstrap.ROOT, "problems.log")) as fh:
            self.assertIn("timed out", fh.read())

    def test_внутренний_потолок_с_запасом_под_внешним_хук_таймаутом(self):
        """Равные потолки — гонка: Claude Code убивает хук раньше, чем сборка успеет
        залогировать таймаут, а start_new_session уводит детей из досягаемости внешнего kill.
        Дефолт build() обязан быть строго меньше timeout'а SessionStart в hooks.json."""
        import inspect
        hooks = json.load(open(os.path.join(
            os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "hooks", "hooks.json")))
        outer = hooks["hooks"]["SessionStart"][0]["hooks"][0]["timeout"]
        inner = inspect.signature(bootstrap.build).parameters["timeout"].default
        self.assertLess(inner, outer)

    def test_плагин_просит_сборку_только_под_свой_процессор(self):
        seen = os.path.join(self._dir.name, "native")
        self._write_build_script(f'echo "$CONTROL_BAR_NATIVE" > "{seen}"\n')
        self.assertTrue(bootstrap.build(os.path.join(self._dir.name, "out.app")))
        with open(seen) as fh:
            self.assertEqual(fh.read(), "1\n")

    def test_таймаут_убивает_всю_группу_а_не_только_bash(self):
        """bash порождает внука и умирает бы один — внук должен уйти вместе с группой."""
        pidfile = os.path.join(self._dir.name, "grandchild.pid")
        self._write_build_script(f"(sleep 30 & echo $! > {pidfile}; wait)\n")
        bootstrap.build(os.path.join(self._dir.name, "out.app"), timeout=1)
        with open(pidfile) as fh:
            pid = int(fh.read().strip())
        # Группа убита SIGKILL'ом — внука-«sleep 30» быть не должно. Ждём, а не спрашиваем
        # мгновенно: build() дожидается только своего прямого ребёнка (bash), а внук после
        # смерти родителя достаётся launchd, и до того как тот его пожнёт, зомби продолжает
        # отвечать на os.kill успехом. На macOS-раннере GitHub эта щель и давала флейк.
        deadline = time.monotonic() + 2
        while True:
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                return
            if time.monotonic() > deadline:
                self.fail("внук сборки пережил таймаут")
            time.sleep(0.01)


@unittest.skipUnless(sys.platform == "darwin", "build.sh зовёт plutil и xattr, они есть только в macOS")
class BuildKeepsWorkingApp(unittest.TestCase):
    """Сборка, которая не запустится, не должна занять место работающего приложения.

    Сбой ad-hoc подписи был предупреждением: build.sh удалял прежний бандл и клал на его место
    неподписанный, а macOS убивает неподписанный arm64-бинарь при запуске. В plugin-канале это
    «значок пропал после обновления», и сказать об этом уже некому.

    Настоящий build.sh с подставными swiftc/lipo/codesign/security/sysctl: проверяется только
    порядок «подпись, проверка, замена», без минуты компиляции и без связки ключей.
    """

    REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    SHIMS = {
        "swiftc": 'while [ $# -gt 0 ]; do\n'
                  '  [ "$1" = "-target" ] && echo "${2%%-*}" >> "$HOME/archs"\n'
                  '  if [ "$1" = "-o" ]; then printf "#!/bin/sh\\n" > "$2"; chmod +x "$2"; fi\n'
                  '  shift\ndone\n',
        "lipo": 'for out; do :; done\ncp "$2" "$out"\n',
        "security": "exit 0\n",
        # Сюда сборка дойти не должна; если дойдёт, настоящий образ и Finder ей не достанутся.
        "hdiutil": "exit 1\n",
        "sysctl": 'case "$2" in\n'
                  '  sysctl.proc_translated) echo "$FAKE_ROSETTA" ;;\n'
                  '  hw.optional.arm64) [ "$FAKE_ARM64" = 1 ] && echo 1 ;;\n'
                  'esac\nexit 0\n',
        # Подменный arch: настоящий -arm64 на Intel-раннере не запустится.
        "arch": 'echo "$1" >> "$HOME/native"\nshift\nFAKE_ROSETTA= exec "$@"\n',
        "codesign": 'case " $* " in\n'
                    '  *" --verify "*) [ "$FAKE_VERIFY" = fail ] && exit 1 ;;\n'
                    '  *" --sign "*) [ "$FAKE_SIGN" = fail ] && exit 1 ;;\n'
                    'esac\nexit 0\n',
    }

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self.addCleanup(self._dir.cleanup)
        self.bin = os.path.join(self._dir.name, "bin")
        os.mkdir(self.bin)
        for name, body in self.SHIMS.items():
            path = os.path.join(self.bin, name)
            with open(path, "w") as fh:
                fh.write("#!/bin/sh\n" + body)
            os.chmod(path, 0o755)
        self.app = os.path.join(self._dir.name, "out", "Agent Control Bar.app")
        self.old = os.path.join(self.app, "old-copy")
        os.makedirs(self.app)
        open(self.old, "w").close()

    def _build(self, *args, sign="ok", verify="ok", arm64="1", native="", rosetta=""):
        env = {"PATH": self.bin + ":/usr/bin:/bin:/usr/sbin:/sbin", "HOME": self._dir.name,
               "TMPDIR": self._dir.name, "CONTROL_BAR_APP": self.app,
               "FAKE_SIGN": sign, "FAKE_VERIFY": verify, "FAKE_ARM64": arm64,
               "CONTROL_BAR_NATIVE": native, "FAKE_ROSETTA": rosetta}
        return subprocess.run(["/bin/bash", os.path.join(self.REPO, "build.sh"), *args],
                              env=env, capture_output=True, text=True, timeout=60)

    def _replaced(self):
        return os.path.exists(os.path.join(self.app, "Contents", "Info.plist"))

    def test_удачная_сборка_заменяет_приложение(self):
        """Положительная проба: с подставными инструментами сборка доходит до замены."""
        result = self._build()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(self._replaced())
        self.assertFalse(os.path.exists(self.old))

    def _archs(self, *args, **kwargs):
        log = os.path.join(self._dir.name, "archs")
        if os.path.exists(log):
            os.remove(log)
        self._build(*args, **kwargs)
        with open(log) as fh:
            return fh.read().split()

    def test_сборка_плагина_только_под_процессор_этого_mac(self):
        """Второй срез удваивал ожидание. Релизный образ уходит всем и остаётся на оба."""
        self.assertEqual(self._archs(native="1"), ["arm64"])
        self.assertEqual(self._archs(native="1", arm64=""), ["x86_64"])
        self.assertEqual(self._archs(), ["arm64", "x86_64"])
        self.assertEqual(self._archs("--dmg", native="1"), ["arm64", "x86_64"])

    def test_из_оболочки_rosetta_сборка_перезапускается_родной(self):
        """Иначе инструменты разработчика только под arm64 не загружаются вовсе."""
        result = self._build(rosetta="1")
        self.assertEqual(result.returncode, 0, result.stderr)
        with open(os.path.join(self._dir.name, "native")) as fh:
            self.assertEqual(fh.read(), "-arm64\n")

    def test_сбой_подписи_на_apple_silicon_оставляет_прежнее_приложение(self):
        result = self._build(sign="fail")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("codesign failed", result.stderr)
        self.assertTrue(os.path.exists(self.old))
        self.assertFalse(self._replaced())

    def test_сбой_подписи_при_сборке_dmg_фатален_и_на_intel(self):
        """Образ уходит всем, в том числе на Apple Silicon: неподписанный публиковать нельзя."""
        result = self._build("--dmg", sign="fail", arm64="")
        self.assertTrue(os.path.exists(self.old), result.stderr)
        self.assertNotEqual(result.returncode, 0)

    def test_сбой_подписи_локальной_сборки_на_intel_остаётся_предупреждением(self):
        """Неподписанный x86_64 на Intel запускается, поэтому там сборка по-прежнему проходит."""
        result = self._build(sign="fail", verify="fail", arm64="")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("WARNING", result.stderr)
        self.assertTrue(self._replaced())

    def test_подпись_не_прошедшая_проверку_оставляет_прежнее_приложение(self):
        result = self._build(verify="fail")
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue(os.path.exists(self.old))
        self.assertFalse(self._replaced())


class WorkingNode(unittest.TestCase):
    """Исполняемый файл ≠ node, который запускается.

    После того как Homebrew обновил llhttp, /opt/homebrew/bin/node оставался исполняемым и падал
    в dyld, не выполнив ни строки. find_node() отдавал его первым, uninstall.js --hooks-only не
    запускался, дубли хуков приложения оставались в settings.json, и lease не забирался. Идея
    пробного запуска — из PR #19.
    """

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self._saved_root = bootstrap.ROOT
        bootstrap.ROOT = self._dir.name

    def tearDown(self):
        bootstrap.ROOT = self._saved_root
        self._dir.cleanup()

    def _exe(self, name, body):
        path = os.path.join(self._dir.name, name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as fh:
            fh.write("#!/bin/sh\n" + body)
        os.chmod(path, 0o755)
        return path

    def _good(self):
        path = self._exe("good-node", "exit 0\n")
        subprocess.run([path])  # macOS scans a new file on its first start: up to 3 s on a busy Mac
        return path

    def _log(self):
        try:
            with open(os.path.join(bootstrap.ROOT, "problems.log")) as fh:
                return fh.read()
        except OSError:
            return ""

    def test_пропускает_исполняемый_но_не_запускающийся(self):
        broken = self._exe("broken-node", "exit 1\n")
        good = self._good()
        self.assertEqual(bootstrap.first_working_node([broken, good]), good)
        self.assertIn(broken + ": exited with code 1", self._log())

    def test_все_битые_дают_none(self):
        broken = self._exe("broken-node", "exit 1\n")
        self.assertIsNone(bootstrap.first_working_node([broken]))

    def test_отсутствующий_кандидат_не_пробуется_и_не_логируется(self):
        good = self._good()
        missing = os.path.join(self._dir.name, "no-such-node")
        self.assertEqual(bootstrap.first_working_node([missing, good]), good)
        self.assertEqual(self._log(), "")

    def test_причина_из_dyld_и_подсказка_brew_попадают_в_лог(self):
        """Ровно то, что пишет dyld мёртвому node; путь — ссылка в Cellar, как у Homebrew."""
        target = self._exe("Cellar/node/25.8.2/bin/node", (
            'echo "dyld[13151]: Library not loaded: /opt/homebrew/opt/llhttp/lib/libllhttp.9.3.dylib" >&2\n'
            'echo "  Referenced from: <E834CE0F> /opt/homebrew/Cellar/node/25.8.2/bin/node" >&2\n'
            "kill -ABRT $$\n"))
        link = os.path.join(self._dir.name, "bin", "node")
        os.makedirs(os.path.dirname(link))
        os.symlink(target, link)
        good = self._good()

        self.assertEqual(bootstrap.first_working_node([link, good]), good)
        log = self._log()
        self.assertIn(link + ": Library not loaded: libllhttp.9.3.dylib", log)
        self.assertIn("usually fixed by: brew upgrade node", log)

    def test_не_homebrew_node_без_подсказки_brew(self):
        broken = self._exe("broken-node", "echo 'TypeError: nope' >&2\nexit 1\n")
        bootstrap.first_working_node([broken])
        self.assertIn(broken + ": TypeError: nope\n", self._log())
        self.assertNotIn("brew", self._log())

    def test_тот_же_битый_node_на_каждом_старте_не_раздувает_лог(self):
        first_broken = self._exe("broken-a", "exit 1\n")
        second_broken = self._exe("broken-b", "exit 2\n")
        bootstrap.first_working_node([first_broken, second_broken])
        once = self._log()
        bootstrap.first_working_node([first_broken, second_broken])
        self.assertEqual(self._log(), once)

    def test_зависший_кандидат_бросается_по_таймауту(self):
        hung = self._exe("hung-node", "exec sleep 30\n")
        good = self._good()
        started = time.monotonic()
        self.assertEqual(bootstrap.first_working_node([hung, good], timeout=0.5, budget=10), good)
        self.assertLess(time.monotonic() - started, 5)
        self.assertIn(hung + ": did not answer within 0.5s", self._log())

    def test_бюджет_поиска_конечен(self):
        """Два зависших подряд съедают бюджет — третий, живой, уже не пробуется: сборке в том же
        хуке нужен её запас, а lease подождёт следующей сессии."""
        first = self._exe("hung-a", "exec sleep 30\n")
        second = self._exe("hung-b", "exec sleep 30\n")
        good = self._good()
        started = time.monotonic()
        self.assertIsNone(bootstrap.first_working_node([first, second, good], timeout=5, budget=0.6))
        self.assertLess(time.monotonic() - started, 3)
        self.assertIn("stopped looking after 0.6s", self._log())

    def test_поиск_uninstall_и_сборка_помещаются_в_таймаут_хука(self):
        """Все трое идут в одном SessionStart под одним потолком из hooks.json."""
        import inspect
        hooks = json.load(open(os.path.join(
            os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "hooks", "hooks.json")))
        outer = hooks["hooks"]["SessionStart"][0]["hooks"][0]["timeout"]
        build = inspect.signature(bootstrap.build).parameters["timeout"].default
        self.assertLess(bootstrap.NODE_SEARCH_BUDGET + bootstrap.UNINSTALL_TIMEOUT + build, outer)

    @unittest.skipUnless(shutil.which("node"), "нужен настоящий node, чтобы запустить uninstall.js")
    def test_lease_забирается_мимо_мёртвого_первого_node(self):
        """Весь путь целиком: мёртвый node первым в списке, настоящий uninstall.js --hooks-only,
        песочница вместо HOME. Дубли хуков приложения уходят, owner.json — за плагином."""
        home = self._dir.name
        root = os.path.join(home, ".claude", "control-bar")
        settings = os.path.join(home, ".claude", "settings.json")
        os.makedirs(root)
        ours = (f"PATH=\"/opt/homebrew/bin:/usr/local/bin${{PATH:+:$PATH}}\" node "
                f"'{os.path.join(root, 'update.js')}' pre")
        with open(settings, "w") as fh:
            json.dump(settings_with([ours, "echo keep-me"]), fh)
        dead = self._exe("dead-node", "kill -ABRT $$\n")
        # The probe gives node NODE_PROBE_TIMEOUT (3 s) to start. On a fresh macOS runner this is
        # the job's first node launch, and a cold start there has taken longer: the real node was
        # then skipped as "did not answer", uninstall.js never ran, and the test failed at random.
        # One untimed launch first; what is under test here is the dead node, not cold-start speed.
        subprocess.run([shutil.which("node"), "-e", ""], check=False)

        names = ("ROOT", "SETTINGS", "OWNER", "PLUGIN_ROOT", "node_candidates")
        saved = {name: getattr(bootstrap, name) for name in names}
        saved_home = os.environ.get("HOME")
        bootstrap.ROOT, bootstrap.SETTINGS = root, settings
        bootstrap.OWNER = os.path.join(root, "owner.json")
        bootstrap.PLUGIN_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        bootstrap.node_candidates = lambda: [dead, shutil.which("node")]
        os.environ["HOME"] = home  # uninstall.js finds settings.json through os.homedir()
        try:
            bootstrap.claim_hooks()
            present = bootstrap.app_hooks_present()
        finally:
            for name, value in saved.items():
                setattr(bootstrap, name, value)
            if saved_home is None:
                os.environ.pop("HOME", None)
            else:
                os.environ["HOME"] = saved_home

        self.assertFalse(present, "дубли хуков приложения остались в settings.json; problems.log:\n"
                         + self._log())
        with open(os.path.join(root, "owner.json")) as fh:
            self.assertEqual(json.load(fh)["channel"], "plugin")
        with open(settings) as fh:
            self.assertIn("echo keep-me", fh.read())

    def test_первыми_пробуются_каталоги_из_PATH_хуков(self):
        """Команды хуков ставят их в начало PATH — их node и будет запущен в хуках."""
        self.assertEqual(bootstrap.node_candidates()[:2],
                         ["/opt/homebrew/bin/node", "/usr/local/bin/node"])


if __name__ == "__main__":
    unittest.main()
