"""Launch the Linux control window and reap orphaned browser descendants."""
import ctypes
import os
from pathlib import Path
import signal
import sys


PR_SET_CHILD_SUBREAPER = 36


def wait_for_tree(window):
    # GTK owns its Gio.Subprocess. Only this dedicated parent may wait for
    # arbitrary children, including ones adopted after the window closes.
    result = None
    while True:
        try:
            pid, status = os.waitpid(-1, 0)
        except InterruptedError:
            continue
        except ChildProcessError:
            if result is None:
                raise
            return result
        if pid == window and result is None and (os.WIFEXITED(status) or os.WIFSIGNALED(status)):
            code = os.waitstatus_to_exitcode(status)
            result = code if code >= 0 else 128 - code


def supervise(args=()):
    # The desktop entry never accepts URLs, paths or arbitrary GTK options.
    if tuple(args) not in ((), ("--control-panel",)):
        return 2
    window = Path(__file__).resolve().with_name("launcher.py")
    if not window.is_file():
        raise FileNotFoundError(window)
    signal.signal(signal.SIGCHLD, signal.SIG_DFL)
    prctl = ctypes.CDLL(None, use_errno=True).prctl
    prctl.argtypes = [ctypes.c_int] + [ctypes.c_ulong] * 4
    if prctl(PR_SET_CHILD_SUBREAPER, 1, 0, 0, 0) != 0:
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error))

    # Keep the desktop activation environment. Never detach the supervisor
    # from its launcher or expose pairing links through inherited streams.
    streams = [(os.POSIX_SPAWN_OPEN, fd, os.devnull, os.O_RDWR, 0) for fd in range(3)]
    pid = os.posix_spawn(sys.executable, [sys.executable, "-I", "-B", str(window), *args],
                         os.environ, file_actions=streams, setsid=True,
                         setsigdef=(signal.SIGPIPE,))
    return wait_for_tree(pid)


if __name__ == "__main__":
    os.umask(0o077)
    try:
        sys.exit(supervise(sys.argv[1:]))
    except OSError:
        # There is no terminal for a desktop entry. Only load GTK on error.
        import gi

        gi.require_version("Gtk", "3.0")
        from gi.repository import Gtk

        dialog = Gtk.MessageDialog(message_type=Gtk.MessageType.ERROR, buttons=Gtk.ButtonsType.CLOSE,
                                   text="RepoPress Studio 无法启动")
        dialog.format_secondary_text("请检查安装是否完整，以及当前系统是否允许接管和回收子进程。")
        dialog.run()
        dialog.destroy()
        sys.exit(1)
