#!/usr/bin/env python3
"""Amnezia RU Split - small Linux GUI.

One window, one toggle button and a live process log. It is a thin front end
for the systemd timer and amnezia-ru-direct.sh; privileged commands are run
through pkexec (or directly when started as root).

Command line:
    amnezia-ru-split-gui            open the window
    amnezia-ru-split-gui --toggle   enable/disable without the window
    amnezia-ru-split-gui --status   print state

Dependencies: python3 + tkinter (package "tk" on Arch/Manjaro,
"python3-tk" on Debian/Ubuntu) and polkit's pkexec for the UAC-like prompt.
"""

import os
import queue
import shutil
import subprocess
import sys
import threading
import time

try:
    import tkinter as tk
    from tkinter import font as tkfont
    from tkinter import messagebox, scrolledtext
except Exception as exc:  # pragma: no cover - depends on the host
    sys.stderr.write(
        "Tkinter is required for the GUI.\n"
        "  Arch/Manjaro: sudo pacman -S tk\n"
        "  Debian/Ubuntu: sudo apt install python3-tk\n"
        f"({exc})\n"
    )
    sys.exit(1)

TITLE = "Amnezia RU Split"
HELPER = "/usr/local/bin/amnezia-ru-direct.sh"
TIMER = "amnezia-ru-direct.timer"
SERVICE = "amnezia-ru-direct.service"
MARKER = "/run/amnezia-ru-split/applied"
VPN_LINK = "/sys/class/net/amn0"

BG = "#080c18"
HEADER = "#0e1a2b"
PANEL = "#0b1120"
BORDER = "#24324a"
TEAL = "#2dd4bf"
TEAL_DIM = "#99f6e4"
PURPLE = "#8b5cf6"
LILAC = "#c4b5fd"
TEXT = "#e2e8f0"
DARK = "#071018"
MUTED = "#94a3b8"
DIM = "#64748b"
RED = "#f87171"
AMBER = "#fbbf24"
GREEN = "#34d399"


def pick_font():
    try:
        families = set(tkfont.families())
    except Exception:
        families = set()
    for name in ("Cascadia Code", "Cascadia Mono", "JetBrains Mono",
                 "DejaVu Sans Mono", "Noto Sans Mono", "Liberation Mono"):
        if name in families:
            return name
    return "TkFixedFont"


def run_quiet(argv):
    try:
        return subprocess.run(argv, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, text=True,
                              timeout=5)
    except Exception:
        return None


def read_status():
    vpn = os.path.exists(VPN_LINK)
    timer = False
    result = run_quiet(["systemctl", "is-active", "--quiet", TIMER])
    if result is not None and result.returncode == 0:
        timer = True
    applied = os.path.exists(MARKER)
    return {"vpn": vpn, "timer": timer, "applied": applied}


def privileged_argv(command):
    if os.geteuid() == 0:
        return ["/bin/bash", "-c", command]
    pkexec = shutil.which("pkexec")
    if pkexec:
        return [pkexec, "/bin/bash", "-c", command]
    return None


APPLY_COMMAND = (f"systemctl enable {TIMER}; systemctl start {TIMER}; "
                 f"systemctl start {SERVICE}")
DISABLE_COMMAND = (f"systemctl disable --now {TIMER}; "
                   f"systemctl stop {SERVICE}; {HELPER} --cleanup")


def cli_toggle():
    if not os.path.exists(HELPER):
        print("amnezia-ru-direct.sh is not installed; run sudo ./install.sh",
              file=sys.stderr)
        return 2
    state = read_status()
    command = DISABLE_COMMAND if state["timer"] else APPLY_COMMAND
    action = "отключение" if state["timer"] else "включение"
    argv = privileged_argv(command)
    if argv is None:
        print("pkexec not found; install polkit or run as root", file=sys.stderr)
        return 2
    print(f"{action} разделения…")
    try:
        return subprocess.run(argv, text=True).returncode
    except Exception as exc:
        print(f"failed: {exc}", file=sys.stderr)
        return 1


def cli_status():
    state = read_status()
    print(f"vpn: {'up' if state['vpn'] else 'down'}")
    print(f"timer: {'active' if state['timer'] else 'inactive'}")
    print(f"routes: {'applied' if state['applied'] else 'not applied'}")


class App:
    def __init__(self, root):
        self.root = root
        self.font_name = pick_font()
        self.messages = queue.Queue()
        self.busy = False
        self.process = None
        self.helper_ok = os.path.exists(HELPER)

        root.title(TITLE)
        root.geometry("860x580")
        root.minsize(700, 460)
        root.configure(bg=BG)

        mono = (self.font_name, 9)
        root.option_add("*Font", mono)

        self._build_ui()
        self._refresh_status()
        self.root.after(120, self._drain)
        self.root.after(3000, self._periodic_status)

    # ------------------------------------------------------------------ ui --
    def _build_ui(self):
        outer = tk.Frame(self.root, bg=BG)
        outer.pack(fill="both", expand=True)

        header = tk.Frame(outer, bg=HEADER, height=100)
        header.pack(fill="x")
        header.pack_propagate(False)

        left = tk.Frame(header, bg=HEADER)
        left.pack(side="left", fill="both", expand=True, padx=(20, 0), pady=12)

        title = tk.Label(
            left, text="AMNEZIA RU SPLIT", bg=HEADER, fg=TEAL_DIM,
            font=(self.font_name, 15, "bold"), anchor="w")
        title.pack(anchor="w")

        self.status = tk.Label(
            left, text="чтение состояния…", bg=HEADER, fg=MUTED,
            font=(self.font_name, 9), anchor="w", justify="left")
        self.status.pack(anchor="w", pady=(4, 0))

        self.button = tk.Button(
            header, text="ПРОВЕРКА…", command=self._on_button,
            bg=TEAL, fg=DARK, activebackground="#5eead4",
            activeforeground=DARK, relief="flat", bd=0,
            font=(self.font_name, 10, "bold"), cursor="hand2",
            disabledforeground="#94a3b8", padx=14, pady=10, width=26)
        self.button.pack(side="right", padx=18, pady=26)

        accent = tk.Canvas(outer, height=3, bg=BG, highlightthickness=0)
        accent.pack(fill="x")
        accent.bind("<Configure>", lambda event: self._gradient(event.widget))

        log_frame = tk.Frame(outer, bg=BORDER)
        log_frame.pack(fill="both", expand=True, padx=18, pady=(14, 10))

        self.log = scrolledtext.ScrolledText(
            log_frame, bg=PANEL, fg=TEXT, insertbackground=TEXT,
            font=(self.font_name, 9), relief="flat", bd=0,
            padx=10, pady=8, wrap="word", state="disabled")
        self.log.pack(fill="both", expand=True, padx=1, pady=1)
        self.log.tag_configure("dim", foreground=DIM)
        self.log.tag_configure("muted", foreground=MUTED)
        self.log.tag_configure("progress", foreground=LILAC)
        self.log.tag_configure("teal", foreground=TEAL_DIM)
        self.log.tag_configure("green", foreground=GREEN)
        self.log.tag_configure("amber", foreground=AMBER)
        self.log.tag_configure("red", foreground=RED)
        self.log.tag_configure("bold", font=(self.font_name, 9, "bold"))

        self.footer = tk.Label(
            outer, text="готово", bg=HEADER, fg=MUTED, anchor="w",
            font=(self.font_name, 8), padx=18, pady=4)
        self.footer.pack(fill="x")

        self._log("AMNEZIA RU SPLIT", "teal", bold=True)
        self._log(f"helper: {HELPER}", "dim")
        if not self.helper_ok:
            self._log("helper не установлен — сначала выполните sudo ./install.sh",
                      "amber")

    def _gradient(self, canvas):
        width = canvas.winfo_width()
        if width <= 1:
            return
        canvas.delete("all")
        steps = max(2, min(128, width))
        for i in range(steps):
            t = i / (steps - 1)
            r = int(45 + (139 - 45) * t)
            g = int(212 + (92 - 212) * t)
            b = int(191 + (246 - 191) * t)
            canvas.create_rectangle(
                int(width * i / steps), 0, int(width * (i + 1) / steps), 3,
                outline="", fill=f"#{r:02x}{g:02x}{b:02x}")

    def _log(self, text, tag="muted", bold=False):
        stamp = time.strftime("%H:%M:%S")
        self.log.configure(state="normal")
        self.log.insert("end", f"[{stamp}] ", "dim")
        self.log.insert("end", text + "\n", (tag, "bold") if bold else tag)
        self.log.see("end")
        self.log.configure(state="disabled")

    # -------------------------------------------------------------- status --
    def _refresh_status(self):
        state = read_status()
        vpn = "подключён" if state["vpn"] else "не подключён"
        if state["timer"]:
            if not state["vpn"]:
                routes = "ждёт подключения VPN"
            elif state["applied"]:
                routes = "маршруты применены"
            else:
                routes = "применяются…"
        else:
            routes = "маршруты выключены"
        self.status.configure(
            text=f"vpn: {vpn}     {routes}     таймер: "
                 f"{'активен' if state['timer'] else 'выключен'}")

        if not self.helper_ok:
            self.button.configure(
                text="НЕ УСТАНОВЛЕНО", state="disabled",
                bg="#334155", fg="#94a3b8")
            return
        if self.busy:
            return
        if state["timer"]:
            self.button.configure(
                text="ОТКЛЮЧИТЬ РАЗДЕЛЕНИЕ", bg=PURPLE, fg=DARK,
                activebackground="#a78bfa", state="normal")
        else:
            self.button.configure(
                text="ВКЛЮЧИТЬ РАЗДЕЛЕНИЕ", bg=TEAL, fg=DARK,
                activebackground="#5eead4", state="normal")

    def _periodic_status(self):
        if not self.busy:
            self._refresh_status()
        self.root.after(3000, self._periodic_status)

    # -------------------------------------------------------------- action --
    def _on_button(self):
        state = read_status()
        if state["timer"]:
            if not messagebox.askyesno(
                    TITLE,
                    "Отключить разделение?\n\nБудут остановлены таймер, маршруты "
                    "и nft-правило. VPN продолжит работать как обычно."):
                return
            command = (f"systemctl disable --now {TIMER}; "
                       f"systemctl stop {SERVICE}; {HELPER} --cleanup")
            title = "отключение разделения"
        else:
            command = (f"systemctl enable {TIMER}; "
                       f"systemctl start {TIMER}; "
                       f"systemctl start {SERVICE}")
            title = "включение разделения"

        argv = privileged_argv(command)
        if argv is None:
            messagebox.showerror(
                TITLE,
                "Не найден pkexec. Установите polkit (пакет polkit) или "
                "запустите GUI от root.")
            return

        self.busy = True
        self.button.configure(text="ВЫПОЛНЯЕТСЯ…", state="disabled",
                              bg="#334155", fg="#94a3b8")
        self._log(title, "progress", bold=True)
        self._log("запуск: " + " ".join(argv[:1]) + " …", "dim")
        threading.Thread(target=self._worker, args=(argv,), daemon=True).start()

    def _worker(self, argv):
        try:
            self.process = subprocess.Popen(
                argv, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                text=True, bufsize=1)
            for line in self.process.stdout:
                self.messages.put(("line", line.rstrip("\n")))
            code = self.process.wait()
            self.messages.put(("done", code))
        except Exception as exc:
            self.messages.put(("line", f"ошибка запуска: {exc}"))
            self.messages.put(("done", 1))

    def _drain(self):
        try:
            while True:
                kind, payload = self.messages.get_nowait()
                if kind == "line":
                    line = payload
                    tag = "muted"
                    if "ошибка" in line.lower() or "error" in line.lower():
                        tag = "red"
                    elif "warning" in line.lower():
                        tag = "amber"
                    self._log(line, tag)
                elif kind == "done":
                    self.busy = False
                    self.process = None
                    if payload == 0:
                        self._log("готово", "green", bold=True)
                        self.footer.configure(text="готово", fg=MUTED)
                    else:
                        self._log(f"команда завершилась с кодом {payload}", "red")
                        self.footer.configure(
                            text=f"ошибка (код {payload})", fg=RED)
                    self._refresh_status()
        except queue.Empty:
            pass
        self.root.after(120, self._drain)


def main():
    args = [a for a in sys.argv[1:] if a]
    if "--toggle" in args:
        return cli_toggle()
    if "--status" in args:
        cli_status()
        return 0
    if "-h" in args or "--help" in args:
        print(__doc__)
        return 0

    root = tk.Tk()
    App(root)
    root.mainloop()
    return 0


if __name__ == "__main__":
    sys.exit(main() or 0)
