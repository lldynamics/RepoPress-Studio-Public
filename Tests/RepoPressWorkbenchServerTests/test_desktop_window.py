"""Run with the system Python in a Linux GTK 3 desktop session."""
from configparser import ConfigParser
import importlib.util
import os
from pathlib import Path
import signal
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Sources/RepoPressWorkbenchServer/desktop"))
import supervisor


class DesktopSupervisorTests(unittest.TestCase):
    def test_desktop_runs_the_supervisor_without_a_terminal(self):
        entry = ConfigParser(interpolation=None)
        entry.read(ROOT / "Packaging/linux/com.repopress.Studio.desktop", encoding="utf-8")
        desktop = entry["Desktop Entry"]
        self.assertEqual(desktop["Terminal"], "false")
        self.assertEqual(desktop["Icon"], "com.repopress.Studio")
        self.assertEqual(desktop["Exec"], "/usr/bin/python3 -I -B /usr/lib/repopress-studio/"
                         "Sources/RepoPressWorkbenchServer/desktop/supervisor.py")
        self.assertEqual(desktop["Actions"], "ControlPanel;")
        self.assertEqual(entry["Desktop Action ControlPanel"]["Exec"], desktop["Exec"] + " --control-panel")

    def test_supervisor_passes_only_the_control_panel_option(self):
        with patch.object(supervisor.ctypes, "CDLL") as libc, patch.object(os, "posix_spawn") as spawn, \
                patch.object(signal, "signal"), patch.object(supervisor, "wait_for_tree", return_value=0):
            libc.return_value.prctl.return_value = 0
            self.assertEqual(supervisor.supervise(["--control-panel"]), 0)
            argv = spawn.call_args.args[1]
            self.assertEqual(argv[1:3], ["-I", "-B"])
            self.assertTrue(argv[3].endswith("/launcher.py"))
            self.assertEqual(argv[4:], ["--control-panel"])
            for invalid in (["/some/folder"], ["--control-panel", "extra"], ["http://example.org/"]):
                self.assertEqual(supervisor.supervise(invalid), 2)
            spawn.assert_called_once()

    def test_waits_past_window_exit_and_retries_interrupts(self):
        events = [(23, 0), InterruptedError(), (27, 7 << 8), (42, 0), ChildProcessError()]
        with patch.object(os, "waitpid", side_effect=events) as wait:
            self.assertEqual(supervisor.wait_for_tree(27), 7)
        self.assertEqual(wait.call_count, len(events))
        self.assertTrue(all(call.args == (-1, 0) for call in wait.call_args_list))

    def test_signal_status_and_missing_window_are_not_success(self):
        with patch.object(os, "waitpid", side_effect=[(27, signal.SIGTERM), ChildProcessError()]):
            self.assertEqual(supervisor.wait_for_tree(27), 128 + signal.SIGTERM)
        with patch.object(os, "waitpid", side_effect=ChildProcessError()):
            self.assertRaises(ChildProcessError, supervisor.wait_for_tree, 27)

    def test_subreaper_failure_does_not_start_an_unsupervised_window(self):
        with patch.object(supervisor.ctypes, "CDLL") as libc, patch.object(os, "posix_spawn") as spawn, \
                patch.object(signal, "signal"):
            libc.return_value.prctl.return_value = -1
            self.assertRaises(OSError, supervisor.supervise)
            spawn.assert_not_called()

    @unittest.skipUnless(sys.platform.startswith("linux"), "Linux subreaper")
    def test_adopts_and_reaps_a_late_descendant_in_an_isolated_process(self):
        with TemporaryDirectory() as folder:
            parent = Path(folder) / "supervisor.py"
            parent.write_bytes(Path(supervisor.__file__).read_bytes())
            # The fixture window exits first. Its child must be adopted by
            # this exact supervisor and disappear before its parent returns.
            (parent.parent / "launcher.py").write_text("""
import os, time
from pathlib import Path
supervisor = os.getppid()
if os.fork():
    os._exit(7)
deadline = time.monotonic() + 3
while os.getppid() != supervisor and time.monotonic() < deadline:
    time.sleep(0.01)
Path(__file__).with_name("child").write_text(f"{os.getpid()} {os.getppid()} {supervisor}")
os._exit(0)
""", encoding="utf-8")
            with subprocess.Popen([sys.executable, "-I", "-B", str(parent)]) as process:
                try:
                    status = process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill()
                    raise
                self.assertEqual(status, 7)
                child, owner, expected = map(int, (parent.parent / "child").read_text().split())
                self.assertEqual(owner, process.pid)
                self.assertEqual(expected, process.pid)
                self.assertFalse(Path(f"/proc/{child}").exists())


class LauncherActionTests(unittest.TestCase):
    """Exercise activation and pipe routing even on build hosts without GTK."""
    def setUp(self):
        spec = importlib.util.spec_from_file_location("launcher_actions", Path(supervisor.__file__).with_name("launcher.py"))
        self.module = importlib.util.module_from_spec(spec)
        repository = Mock()
        repository.Gtk.Application = object
        with patch.dict(sys.modules, {"gi": Mock(), "gi.repository": repository}):
            spec.loader.exec_module(self.module)
        app = self.app = object.__new__(self.module.Launcher)
        app.activate = Mock()
        app.start = Mock()
        app.render = Mock()
        app.stop = Mock()
        app.child = Mock()
        app.dialog = app.timer = app.pending = None
        app.origin = "http://127.0.0.1:48912"
        app.state = "off"
        self.stream = Mock()
        self.command = Mock()
        self.command.get_options_dict.return_value.contains.return_value = False

    def test_open_starts_once_and_control_panel_never_opens_a_browser(self):
        app = self.app
        option = self.command.get_options_dict.return_value.contains
        option.return_value = True
        self.assertEqual(app.do_command_line(self.command), 0)
        option.assert_called_once_with("control-panel")
        app.activate.assert_called_once()
        app.start.assert_not_called()
        option.return_value = False
        app.do_command_line(self.command)
        for app.state in ("starting", "stopping"):
            app.do_command_line(self.command)
        app.start.assert_called_once()
        app.state = "on"
        option.return_value = True
        app.do_command_line(self.command)
        app.child.get_stdin_pipe.assert_not_called()
        option.return_value = False
        app.do_command_line(self.command)
        app.do_command_line(self.command)
        app.child.get_stdin_pipe().write_all.assert_called_once_with(b"open\n", None)
        link = app.origin + "/#code=" + "a" * 64
        self.stream.read_line_finish_utf8.return_value = (link, len(link))
        with patch.object(self.module, "open_workbench", return_value=True) as launch:
            app.receive(self.stream, None, app.child)
            launch.assert_called_once_with(link)
        self.assertIsNone(app.pending)
        app.start.assert_called_once()

    def test_manual_pairing_is_explicit_and_does_not_open_another_browser(self):
        app = self.app
        app.state = "on"
        app.show_manual_connection = Mock()
        app.request_link(None, "manual")
        app.open_again()
        app.child.get_stdin_pipe().write_all.assert_called_once_with(b"open\n", None)
        link = app.origin + "/#code=" + "b" * 64
        self.stream.read_line_finish_utf8.return_value = (link, len(link))
        with patch.object(self.module, "open_workbench") as launch:
            app.receive(self.stream, None, app.child)
            launch.assert_not_called()
        app.show_manual_connection.assert_called_once_with("b" * 64)
        app.dialog = Mock()
        app.do_command_line(self.command)
        app.dialog.show.assert_called_once()
        app.child.get_stdin_pipe().write_all.assert_called_once()

    def test_wrong_origin_and_late_callbacks_never_open_links(self):
        app = self.app
        app.state = "on"
        app.open_again()
        link = "http://127.0.0.1:48913/#code=" + "c" * 64
        self.stream.read_line_finish_utf8.return_value = (link, len(link))
        with patch.object(self.module, "open_workbench") as launch:
            app.receive(self.stream, None, Mock())
            self.stream.read_line_finish_utf8.assert_not_called()
            app.receive(self.stream, None, app.child)
            app.stop.assert_called_once()
            launch.assert_not_called()


class BrowserLaunchTests(unittest.TestCase):
    link = "http://127.0.0.1:38123/#code=" + "a" * 64

    def test_desktop_handler_has_priority(self):
        from launcher import Gio, open_workbench

        with patch.object(Gio, "AppInfo") as apps:
            apps.launch_default_for_uri.return_value = True
            self.assertTrue(open_workbench(self.link))
            apps.launch_default_for_uri.assert_called_once_with(self.link, None)
            apps.create_from_commandline.assert_not_called()

    def test_missing_http_association_uses_graphical_alternative(self):
        from launcher import Gio, GLib, open_workbench

        with patch.object(Gio, "AppInfo") as apps, patch.object(os, "access", return_value=True):
            apps.launch_default_for_uri.side_effect = GLib.Error.new_literal(
                Gio.io_error_quark(), "no handler", Gio.IOErrorEnum.NOT_SUPPORTED)
            apps.get_default_for_uri_scheme.return_value = None
            app = apps.create_from_commandline.return_value
            app.launch_uris.return_value = True
            self.assertTrue(open_workbench(self.link))
            apps.create_from_commandline.assert_called_once_with(
                "/usr/bin/x-www-browser", None, Gio.AppInfoCreateFlags.SUPPORTS_URIS)
            app.launch_uris.assert_called_once_with([self.link], None)

    def test_does_not_override_existing_preferences_or_retry_denied_requests(self):
        from launcher import Gio, GLib, open_workbench

        for code, handler, available in (
            (Gio.IOErrorEnum.PERMISSION_DENIED, None, True),
            (Gio.IOErrorEnum.CANCELLED, None, True),
            (Gio.IOErrorEnum.NOT_FOUND, object(), True),
            (Gio.IOErrorEnum.NOT_SUPPORTED, None, False),
        ):
            with self.subTest(code=code, available=available), patch.object(Gio, "AppInfo") as apps, \
                    patch.object(os, "access", return_value=available):
                apps.launch_default_for_uri.side_effect = GLib.Error.new_literal(
                    Gio.io_error_quark(), "launch failed", code)
                apps.get_default_for_uri_scheme.return_value = handler
                self.assertRaises(GLib.Error, open_workbench, self.link)
                apps.create_from_commandline.assert_not_called()


class DesktopWindowTests(unittest.TestCase):
    def test_cancel_shutdown_restores_both_slider_and_service_state(self):
        from launcher import Gio, Launcher

        app = Launcher()
        app.set_flags(Gio.ApplicationFlags.NON_UNIQUE)
        app.register(None)
        app.activate()
        self.addCleanup(app.window.destroy)
        self.assertFalse(app.switch.get_active())
        self.assertFalse(app.browser.get_sensitive())
        self.assertTrue(app.choose.get_sensitive())
        app.start = Mock()
        app.confirm_stop = Mock(return_value=False)
        app.stop = Mock()
        app.render("on")
        for attempt in (1, 2):
            app.switch.set_active(False)
            self.assertEqual(app.confirm_stop.call_count, attempt)
            self.assertTrue(app.switch.get_active())
            self.assertTrue(app.switch.get_state())
            self.assertTrue(app.browser.get_sensitive())
            self.assertFalse(app.choose.get_sensitive())
        app.stop.assert_not_called()
        app.start.assert_not_called()
        app.confirm_stop.return_value = True
        app.switch.set_active(False)
        app.stop.assert_called_once_with()


if __name__ == "__main__":
    unittest.main()
