"""Desktop launcher for RepoPress Studio's local web app."""
import os
from pathlib import Path
import re
import signal
import sys

import gi

gi.require_version("Gtk", "3.0")
from gi.repository import Gio, GLib, Gtk, Pango

HERE = Path(__file__).resolve().parent
APP_ID = "com.repopress.Studio"
LINK = re.compile(r"(?P<origin>http://127\.0\.0\.1:(?P<port>[1-9][0-9]{0,4}))/#code=(?P<code>[0-9a-f]{64})")


def open_workbench(link):
    """Prefer the desktop association, including a configured desktop portal."""
    try:
        return Gio.AppInfo.launch_default_for_uri(link, None)
    except GLib.Error as error:
        # Minimal desktops may lack an HTTP handler but still have Debian's
        # graphical browser alternative. Never retry a denial or cancellation.
        missing = any(error.matches(Gio.io_error_quark(), code) for code in
                      (Gio.IOErrorEnum.NOT_SUPPORTED, Gio.IOErrorEnum.NOT_FOUND))
        browser = "/usr/bin/x-www-browser"
        if (not missing or Gio.AppInfo.get_default_for_uri_scheme("http") is not None
                or not os.access(browser, os.X_OK)):
            raise
        # Pass the validated loopback URI as data, never as a command line.
        app = Gio.AppInfo.create_from_commandline(browser, None, Gio.AppInfoCreateFlags.SUPPORTS_URIS)
        return app.launch_uris([link], None)


class Launcher(Gtk.Application):
    def __init__(self):
        super().__init__(application_id=APP_ID, flags=Gio.ApplicationFlags.HANDLES_COMMAND_LINE)
        self.add_main_option("control-panel", 0, GLib.OptionFlags.NONE, GLib.OptionArg.NONE,
                             "Show the launcher without opening a browser", None)
        self.window = self.child = self.timer = None
        self.pending = self.dialog = self.origin = None
        self.updating = self.quitting = False
        self.config = Path(GLib.get_user_config_dir()) / "repopress-studio" / "folder"
        self.storage = Path(GLib.get_user_data_dir()) / "repopress-studio" / "workspaces"
        documents = GLib.get_user_special_dir(GLib.UserDirectory.DIRECTORY_DOCUMENTS)
        self.default = (Path(documents) if documents else Path.home() / "Documents") / "RepoPress"
        try:
            saved = Path(self.config.read_text(encoding="utf-8"))
            self.folder = saved if saved.is_absolute() else self.default
        except (OSError, UnicodeError):
            self.folder = self.default

    def do_command_line(self, command):
        # GApplication forwards repeated icon launches to this primary instance.
        if self.dialog:
            self.dialog.show()
            return 0
        self.activate()
        if not command.get_options_dict().contains("control-panel"):
            if self.state == "off":
                self.start()
            elif self.state == "on":
                self.open_again()
        return 0

    def do_activate(self):
        if self.window:
            self.window.present()
            return
        self.window = Gtk.ApplicationWindow(application=self, title="RepoPress Studio · 启动器")
        # An unpackaged source checkout has no installed hicolor icon yet.
        icon = APP_ID if Gtk.IconTheme.get_default().has_icon(APP_ID) else "accessories-text-editor"
        self.window.set_icon_name(icon)
        self.window.set_default_size(458, -1)
        self.window.connect("delete-event", self.close_window)
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=18, margin=24)
        self.window.add(box)
        top = Gtk.Box(spacing=14)
        box.add(top)
        top.add(Gtk.Image.new_from_icon_name(icon, Gtk.IconSize.DIALOG))
        labels = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=5, hexpand=True)
        top.add(labels)
        self.status = Gtk.Label(xalign=0)
        self.hint = Gtk.Label(xalign=0)
        self.hint.get_style_context().add_class("dim-label")
        labels.add(self.status)
        labels.add(self.hint)
        self.switch = Gtk.Switch(valign=Gtk.Align.CENTER)
        self.switch.get_accessible().set_name("本机工作台")
        self.switch.connect("state-set", self.toggle)
        top.add(self.switch)
        box.add(Gtk.Separator())
        row = Gtk.Box(spacing=12)
        box.add(row)
        folder = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=5, hexpand=True)
        row.add(folder)
        folder.add(Gtk.Label(label="文章或站点文件夹", xalign=0))
        self.path = Gtk.Label(xalign=0, ellipsize=Pango.EllipsizeMode.MIDDLE, max_width_chars=28)
        self.path.get_style_context().add_class("dim-label")
        folder.add(self.path)
        self.choose = Gtk.Button(label="选择文件夹…", valign=Gtk.Align.CENTER)
        self.choose.connect("clicked", self.select_folder)
        row.add(self.choose)
        self.notice = Gtk.Label(xalign=0, wrap=True, max_width_chars=38)
        self.notice.set_no_show_all(True)
        box.add(self.notice)
        actions = Gtk.Box(spacing=12)
        box.add(actions)
        self.manual = Gtk.Button(label="手动连接…", height_request=42)
        self.manual.connect("clicked", self.request_link, "manual")
        actions.add(self.manual)
        self.browser = Gtk.Button(label="在浏览器中打开", height_request=42, hexpand=True)
        self.browser.get_style_context().add_class("suggested-action")
        self.browser.connect("clicked", self.open_again)
        actions.add(self.browser)
        self.render("off")
        self.window.show_all()

    def render(self, state, message=""):
        self.state = state
        self.updating = True
        # GTK moves the slider before state-set. Cancelling a stop leaves
        # the backend state unchanged, so restore the slider explicitly too.
        enabled = state in ("starting", "on")
        self.switch.set_active(enabled)
        self.switch.set_state(enabled)
        self.switch.set_sensitive(state in ("off", "on"))
        self.updating = False
        self.choose.set_sensitive(state == "off")
        self.browser.set_sensitive(state == "on" and not self.pending)
        self.manual.set_sensitive(state == "on" and not self.pending)
        title, hint = {
            "off": ("工作台已关闭", "开启后自动打开默认浏览器"),
            "starting": ("正在启动…", "准备本机工作台"),
            "on": ("工作台已开启", "仅本机可访问 · 最小化后继续运行"),
            "stopping": ("正在关闭…", "正在结束本机连接"),
        }[state]
        self.status.set_markup(f'<span size="large" weight="bold">{title}</span>')
        self.hint.set_text(hint)
        self.path.set_text(str(self.folder))
        self.path.set_tooltip_text(str(self.folder))
        self.notice.set_text(message)
        self.notice.set_visible(bool(message))

    def select_folder(self, _button):
        picker = Gtk.FileChooserNative.new("选择文章或站点文件夹", self.window,
                                          Gtk.FileChooserAction.SELECT_FOLDER, "选择", "取消")
        picker.set_local_only(True)
        if self.folder.is_dir():
            picker.set_current_folder(str(self.folder))
        self.dialog = picker
        if picker.run() == Gtk.ResponseType.ACCEPT and picker.get_filename():
            self.folder = Path(picker.get_filename())
            self.render("off")
        self.dialog = None
        picker.destroy()

    def toggle(self, _switch, active):
        if self.updating:
            return False
        if active and self.state == "off":
            self.start()
        elif not active and self.state == "on":
            if self.confirm_stop():
                self.stop()
            else:
                self.render(self.state)
        return True

    def start(self):
        try:
            if self.folder == self.default:
                self.folder.mkdir(mode=0o700, parents=True, exist_ok=True)
            folder = self.folder.resolve(strict=True)
            storage = self.storage.resolve()
            if (not folder.is_dir() or folder in (Path("/"), Path.home(), *storage.parents)
                    or folder.is_relative_to(storage)):
                raise ValueError
        except (OSError, ValueError, RuntimeError):
            self.render("off", "请选择可访问的文章或站点文件夹，避免使用主目录或系统目录。")
            return
        node = HERE.parents[2] / "node"
        args = [str(node) if node.is_file() else "node", str(HERE / "session.mjs"),
                str(folder), str(self.storage)]
        flags = Gio.SubprocessFlags.STDIN_PIPE | Gio.SubprocessFlags.STDOUT_PIPE | Gio.SubprocessFlags.STDERR_SILENCE
        try:
            self.child = Gio.Subprocess.new(args, flags)
        except GLib.Error:
            self.render("off", "无法启动 Node.js 24，请检查安装。")
            return
        self.render("starting")
        self.timer = GLib.timeout_add_seconds(20, self.timeout, self.child)
        self.child.wait_async(None, self.finished)
        stream = Gio.DataInputStream.new(self.child.get_stdout_pipe())
        stream.read_line_async(GLib.PRIORITY_DEFAULT, None, self.receive, self.child)

    def receive(self, stream, result, child):
        if self.child != child or self.state == "stopping":
            return
        try:
            line, _ = stream.read_line_finish_utf8(result)
        except GLib.Error:
            line = None
        if line is None:
            return  # wait_async owns the state transition on child exit
        match = LINK.fullmatch(line)
        request, self.pending = self.pending, None
        if match and int(match["port"]) <= 65535 and (
                self.state == "starting" or (request and self.origin == match["origin"])):
            self.cancel_timer()
            warning = ""
            if self.state == "starting":
                self.origin = match["origin"]
                try:
                    self.config.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
                    GLib.file_set_contents(str(self.config), str(self.folder).encode())
                except (OSError, GLib.Error):
                    warning = "无法记住文件夹，下次启动请重新选择。"
            self.render("on", warning)
            if request == "manual" and not self.dialog:
                self.show_manual_connection(match["code"])
            elif not self.dialog:
                try:
                    opened = open_workbench(line)
                except GLib.Error:
                    opened = False
                if not opened:
                    self.render("on", "无法打开默认浏览器。请点“手动连接”，或设置默认浏览器后重试。")
        elif line == "retry" and self.state == "on":
            self.render("on", "打开次数过多，请稍后重试。")
        else:
            self.stop("启动失败，请检查文件夹和安装。")
            return
        if self.child == child and self.state != "stopping":
            stream.read_line_async(GLib.PRIORITY_DEFAULT, None, self.receive, child)

    def open_again(self, _button=None):
        self.request_link(_button, "browser")

    def request_link(self, _button, action):
        if self.state == "on" and not self.pending and not self.dialog:
            self.pending = action
            self.render("on")
            try:
                self.child.get_stdin_pipe().write_all(b"open\n", None)
            except GLib.Error:
                self.stop("与工作台的连接已中断，请重新开启。")

    def show_manual_connection(self, code):
        # Never put a credential on the clipboard automatically or persist it.
        dialog = Gtk.MessageDialog(transient_for=self.window, modal=True, buttons=Gtk.ButtonsType.CLOSE,
                                   text="手动连接本机工作台")
        dialog.format_secondary_text("在本机浏览器打开下方地址，粘贴一次性配对码。配对码两分钟内有效，请勿分享。")
        area = dialog.get_message_area()
        for title, value in (("本机地址", self.origin), ("一次性配对码", code)):
            area.add(Gtk.Label(label=title, xalign=0))
            field = Gtk.Entry(text=value, editable=False, width_chars=40)
            field.get_accessible().set_name(title)
            area.add(field)
        self.dialog = dialog
        dialog.show_all()
        dialog.run()
        self.dialog = None
        dialog.destroy()

    def cancel_timer(self):
        if self.timer:
            GLib.source_remove(self.timer)
            self.timer = None

    def timeout(self, child):
        self.timer = None
        if self.child == child:
            if self.state == "starting":
                self.stop("启动超时，请检查文件夹后重试。")
            elif self.state == "stopping":
                child.force_exit()
        return GLib.SOURCE_REMOVE

    def stop(self, message=""):
        self.cancel_timer()
        self.render("stopping", message)
        self.timer = GLib.timeout_add_seconds(10, self.timeout, self.child)
        try:
            self.child.get_stdin_pipe().close(None)
        except GLib.Error:
            self.child.send_signal(signal.SIGTERM)

    def finished(self, child, result):
        child.wait_finish(result)
        if self.child != child:
            return
        self.cancel_timer()
        self.child = None
        self.origin = self.pending = None
        if self.dialog:
            self.dialog.response(Gtk.ResponseType.CANCEL)
        if self.quitting:
            self.quit()
        elif self.state == "stopping":
            self.render("off", self.notice.get_text())
        else:
            self.render("off", "工作台意外退出，请检查文件夹权限和 Node.js 24 后重试。")

    def confirm_stop(self):
        dialog = Gtk.MessageDialog(transient_for=self.window, modal=True,
                                   message_type=Gtk.MessageType.QUESTION, text="关闭工作台？")
        dialog.format_secondary_text("浏览器将断开连接。请先在浏览器中保存文章。")
        dialog.add_button("继续运行", Gtk.ResponseType.CANCEL)
        dialog.add_button("关闭工作台", Gtk.ResponseType.ACCEPT)
        dialog.set_default_response(Gtk.ResponseType.CANCEL)
        self.dialog = dialog
        accepted = dialog.run() == Gtk.ResponseType.ACCEPT
        self.dialog = None
        dialog.destroy()
        return accepted and self.child is not None

    def close_window(self, *_):
        if not self.child:
            return False
        if self.state == "on" and not self.confirm_stop():
            return True
        self.quitting = True
        if self.state != "stopping":
            self.stop()
        return True


if __name__ == "__main__":
    os.umask(0o077)
    sys.exit(Launcher().run(sys.argv))
