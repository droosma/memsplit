# /// script
# requires-python = ">=3.12"
# dependencies = ["textual==8.2.8"]
# ///
"""Full-screen interface for memsplit. Shows and picks splits; every change goes through the memsplit command."""

import json
import os
import re
import subprocess
from pathlib import Path

from rich.table import Table
from rich.text import Text
from textual import on, work
from textual.app import App, ComposeResult
from textual.binding import Binding
from textual.containers import Vertical
from textual.screen import ModalScreen
from textual.widgets import Footer, OptionList, Static
from textual.widgets.option_list import Option

MEMSPLIT = os.environ.get("MEMSPLIT_BIN", str(Path.home() / ".local/bin/memsplit"))
STEP = 4  # GB per key press
UBUNTU_MIN = 8
REFRESH = 5  # seconds

# (used, free) background colours; the text on them is dark on used and light on free
GPU, UBUNTU, WINDOWS = ("#76b900", "#3d5c0c"), ("#f28a4b", "#7a3f1b"), ("#5aa9e6", "#2b5678")
ABOUT = {
    "gpu": "Room for the biggest models",
    "balanced": "An even mix",
    "ubuntu": "More RAM for Ubuntu",
    "nobasalt": "No local models, most RAM",
}


def bar(width: int, usable: int, parts: list[tuple[str, int, tuple[str, str], float | None]]) -> Text:
    """A stacked bar. Each part is (label, GB, colours, share in use or None when unknown)."""
    text = Text(no_wrap=True)
    edges, total = [0], 0
    for _, size, _, _ in parts:
        total += size
        edges.append(round(width * total / usable))
    for (label, size, (solid, dim), used), start, end in zip(parts, edges, edges[1:]):
        cells = end - start
        name = next((n for n in (f" {label} {size}", f" {size}", "") if len(n) <= cells), "")
        split = cells if used is None else round(cells * min(max(used, 0), 1))
        padded = name.ljust(cells)
        text.append(padded[:split], f"bold #101010 on {solid}")
        text.append(padded[split:], f"bold #f4f4f4 on {dim}")
    return text


class SplitList(OptionList):
    BINDINGS = [
        Binding("left", "app.tweak('gpu', -1)", "GPU", key_display="←/→"),
        Binding("right", "app.tweak('gpu', 1)", show=False),
        Binding("left_square_bracket", "app.tweak('ubuntu', -1)", "Ubuntu", key_display="[ ]"),
        Binding("right_square_bracket", "app.tweak('ubuntu', 1)", show=False),
        Binding("enter", "select", "Apply", key_display="↵"),
    ]


class Ask(ModalScreen[str | None]):
    """A question with a few answers. Returns the id of the answer, or None."""

    BINDINGS = [Binding("escape,q", "dismiss(None)", "Cancel")]

    def __init__(self, title: str, body: Text, answers: list[tuple[str, str]]) -> None:
        super().__init__()
        self.question, self.body, self.answers = title, body, answers

    def compose(self) -> ComposeResult:
        with Vertical(id="dialog") as dialog:
            dialog.border_title = self.question
            yield Static(self.body, id="body")
            yield OptionList(*(Option(label, id=key) for key, label in self.answers), Option("Cancel", id="cancel"))

    @on(OptionList.OptionSelected)
    def answer(self, event: OptionList.OptionSelected) -> None:
        self.dismiss(None if event.option.id == "cancel" else event.option.id)


class MemsplitApp(App):
    TITLE = "memsplit"
    ENABLE_COMMAND_PALETTE = False
    CSS = """
    Screen { layout: vertical; padding: 0 1; }
    .panel { border: round $surface-lighten-3; border-title-color: $text; border-title-style: bold; padding: 0 1; height: auto; }
    #splits { border: round $surface-lighten-3; border-title-color: $text; border-title-style: bold; padding: 0 1;
              height: 1fr; min-height: 5; background: transparent; }
    #splits:focus { border: round $primary; }
    #after { min-height: 5; }
    Ask { align: center middle; background: $background 60%; }
    #dialog { width: 64; max-width: 95%; height: auto; border: round $primary; border-title-style: bold; padding: 1 2; background: $surface; }
    #dialog OptionList { height: auto; margin-top: 1; border: none; background: transparent; }
    """
    BINDINGS = [
        Binding("b", "basalt", "Basalt on/off"),
        Binding("c", "check", "Firmware"),
        Binding("u", "update", "Update", show=False),
        Binding("q", "quit", "Quit"),
    ]

    state: dict | None = None
    choice: dict | None = None  # the highlighted split
    gpu = ubuntu = 0  # what Enter would apply; differs from the choice after a tweak

    def compose(self) -> ComposeResult:
        yield Static("Reading the current split...", id="now", classes="panel")
        yield SplitList(id="splits")
        yield Static(id="after", classes="panel")
        yield Footer()

    def on_mount(self) -> None:
        self.query_one("#now").border_title = "Now"
        self.query_one("#splits").border_title = "Splits"
        self.query_one("#after").border_title = "After"
        self.set_interval(REFRESH, self.refresh_state)
        self.refresh_state()
        self.look_for_update()

    def on_resize(self) -> None:
        self.call_after_refresh(self.draw)

    # --- state

    @work(thread=True, exclusive=True)
    def refresh_state(self) -> None:
        try:
            done = subprocess.run([MEMSPLIT, "json"], capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=30)
            state, problem = json.loads(done.stdout), None
        except (OSError, ValueError, subprocess.TimeoutExpired) as error:
            state, problem = None, str(error)
        self.call_from_thread(self.use_state, state, problem)

    @work(thread=True, group="update")
    def look_for_update(self) -> None:
        try:
            done = subprocess.run([MEMSPLIT, "update", "--check"], capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=30)
        except (OSError, subprocess.TimeoutExpired):
            return
        if found := re.match(r"memsplit (\S+) is available", done.stdout):
            self.call_from_thread(self.show_update, found[1])

    def show_update(self, version: str) -> None:
        self.query_one("#now").border_subtitle = f"version {version} is available, press u"

    def use_state(self, state: dict | None, problem: str | None) -> None:
        if state is None:
            if self.state is None:
                self.query_one("#now", Static).update(Text(f"Could not read the state: {problem}", "red"))
            return
        old, self.state = self.state, state
        # Rebuild the list only when a row changes, so the refresh does not disturb the cursor.
        if old is None or any(old[k] != state[k] for k in ("presets", "models", "gpu", "ubuntu", "pending_gpu", "pending_ubuntu")):
            self.fill_list()
        self.draw()

    @property
    def rows(self) -> list[dict]:
        return [dict(r, model=False) for r in self.state["presets"]] + [dict(r, model=True) for r in self.state["models"]]

    def windows(self, gpu: int, ubuntu: int) -> int:
        return self.state["usable"] - gpu - ubuntu

    def fill_list(self) -> None:
        splits, s = self.query_one("#splits", SplitList), self.state
        keep = self.choice["name"] if self.choice else None
        tweak = (self.gpu, self.ubuntu) if self.choice and self.tweaked else None

        def row(name: str, about: str, gpu: object, ubuntu: object, windows: object, mark: Text | str, style: str = "") -> Table:
            grid = Table.grid(expand=True, padding=(0, 1))
            grid.add_column(width=9, no_wrap=True)
            grid.add_column(ratio=1, no_wrap=True, overflow="ellipsis")
            for _ in range(3):
                grid.add_column(width=7, justify="right", no_wrap=True)
            grid.add_column(width=8, justify="right", no_wrap=True)
            grid.add_row(name, Text(about, "dim"), str(gpu), str(ubuntu), str(windows), mark, style=style)
            return grid

        options: list[Option] = [Option(row("", "", "GPU", "Ubuntu", "Windows", "", "dim"), disabled=True)]
        for r in self.rows:
            if r["model"] and not options[-1].id.startswith("model:"):
                options.append(Option(Text("Basalt models", "bold dim"), disabled=True, id="model:"))
            mark: Text | str = ""
            if self.running(r["gpu"], r["ubuntu"]):
                mark = Text("current", "bold")
            elif r["model"] and (s["gpu"] or 0) >= r["gpu"]:
                mark = Text("fits", "green")
            about = f"{r['weights']:g} GB of weights" + ("" if r["measured"] else ", estimate") if r["model"] else ABOUT.get(r["name"], "")
            key = f"{'model' if r['model'] else 'preset'}:{r['name']}"
            options.append(Option(row(r["name"], about, r["gpu"], r["ubuntu"], self.windows(r["gpu"], r["ubuntu"]), mark), id=key))
        splits.clear_options()
        splits.add_options(options)
        wanted = next((r for r in self.rows if r["name"] == keep), None) or next(
            (r for r in self.rows if self.running(r["gpu"], r["ubuntu"])), self.rows[0])
        splits.highlighted = splits.get_option_index(f"{'model' if wanted['model'] else 'preset'}:{wanted['name']}")
        self.pick(wanted)
        if tweak:
            self.gpu, self.ubuntu = tweak

    def running(self, gpu: int, ubuntu: int) -> bool:
        s = self.state
        return (gpu, ubuntu) == (s["gpu"], s["ubuntu"]) and not s["pending_gpu"] and not s["pending_ubuntu"]

    @property
    def tweaked(self) -> bool:
        return (self.gpu, self.ubuntu) != (self.choice["gpu"], self.choice["ubuntu"])

    @property
    def basalt_after(self) -> bool:
        """Whether Basalt is on after applying. Same rules as the memsplit command; a tweak keeps the row's rule."""
        if self.choice["name"] == "nobasalt":
            return False
        if self.choice["model"]:
            return True
        return bool(self.state["basalt_enabled"])

    def pick(self, row: dict) -> None:
        self.choice, self.gpu, self.ubuntu = row, row["gpu"], row["ubuntu"]

    # --- drawing

    def draw(self) -> None:
        if not self.state or not self.choice:
            return
        s = self.state
        now, after = self.query_one("#now", Static), self.query_one("#after", Static)
        width = max(now.content_size.width, 20)

        gpu_total, ubuntu_total = s.get("gpu_total_mib") or 0, s["ubuntu_total_mib"]
        gpu_used, ubuntu_used = s.get("gpu_used_mib") or 0, ubuntu_total - s["ubuntu_available_mib"]
        gpu_gb, ubuntu_gb = s["gpu"] or 0, round(ubuntu_total / 1024) if s["pending_ubuntu"] else s["ubuntu"]
        text = bar(width, s["usable"], [
            ("GPU", gpu_gb, GPU, gpu_used / gpu_total if gpu_total else 0),
            ("Ubuntu", ubuntu_gb, UBUNTU, ubuntu_used / ubuntu_total),
            ("Windows", self.windows(gpu_gb, ubuntu_gb), WINDOWS, None),
        ])
        text.append("\nIn use: ")
        text.append(f"GPU {gpu_used / 1024:.0f} of {gpu_total / 1024:.0f} GB", GPU[0])
        text.append(", ")
        text.append(f"Ubuntu {ubuntu_used / 1024:.0f} of {ubuntu_total / 1024:.0f} GB", UBUNTU[0])
        text.append("    Basalt ")
        text.append("● on" if s["basalt_running"] else "○ off", "green" if s["basalt_running"] else "dim")
        waiting = [f"{n} {s[k]} GB" for n, k in (("GPU", "pending_gpu"), ("Ubuntu", "pending_ubuntu")) if s[k]]
        if waiting:
            text.append(f"\nWaiting for a restart: {', '.join(waiting)}", "yellow")
        now.update(text)

        windows = self.windows(self.gpu, self.ubuntu)
        after.border_title = f"After: {'custom' if self.tweaked else self.choice['name']}"
        text = bar(width, s["usable"], [
            ("GPU", self.gpu, GPU, None), ("Ubuntu", self.ubuntu, UBUNTU, None), ("Windows", windows, WINDOWS, None),
        ])
        text.append("\n")
        changes = [("GPU", self.gpu - gpu_gb, GPU), ("Ubuntu", self.ubuntu - ubuntu_gb, UBUNTU),
                   ("Windows", windows - self.windows(gpu_gb, ubuntu_gb), WINDOWS)]
        changes = [c for c in changes if c[1]]
        for i, (name, diff, colour) in enumerate(changes):
            text.append(", " if i else "")
            text.append(f"{name} {diff:+d} GB".replace("-", "−"), colour[0])
        if not changes:
            text.append("Same split as now")
        text.append("\n")
        text.append_text(self.notes())
        after.update(text)

    def notes(self) -> Text:
        s, parts = self.state, []
        parts.append(("No restart needed", "green") if self.running(self.gpu, self.ubuntu) else ("Needs a Windows restart", "yellow"))
        if self.basalt_after != bool(s["basalt_enabled"]):
            parts.append(("turns Basalt on", "green") if self.basalt_after else ("turns Basalt off", "yellow"))
        if self.gpu in (s["gpu_min"], s["gpu_max"]):
            parts.append(("NVIDIA warns this GPU size may be unstable", "red"))
        elif self.basalt_after and s["models"] and not any(m["gpu"] <= self.gpu for m in s["models"]):
            parts.append(("no Basalt model fits", "red"))
        text = Text()
        for i, (part, style) in enumerate(parts):
            text.append(", " if i else "")
            text.append(part, style)
        return text

    # --- actions

    @on(OptionList.OptionHighlighted, "#splits")
    def highlighted(self, event: OptionList.OptionHighlighted) -> None:
        name = (event.option.id or "").partition(":")[2]
        row = next((r for r in self.rows if r["name"] == name), None)
        # The refresh highlights the same row again; that must not undo a tweak.
        if row and (self.choice is None or row["name"] != self.choice["name"]):
            self.pick(row)
            self.draw()

    def action_tweak(self, part: str, direction: int) -> None:
        if not self.state or not self.choice:
            return
        s, gpu, ubuntu = self.state, self.gpu, self.ubuntu
        if part == "gpu":
            top = min(s["gpu_max"], s["usable"] - s["min_windows"] - ubuntu)
            gpu = min(max(gpu + direction * STEP, s["gpu_min"]), top)
        else:
            top = s["usable"] - s["min_windows"] - gpu
            ubuntu = min(max(ubuntu + direction * STEP, UBUNTU_MIN), top)
        if (gpu, ubuntu) == (self.gpu, self.ubuntu):
            self.notify(f"That is the limit. Windows keeps at least {s['min_windows']} GB." if direction > 0 else "That is the minimum.", timeout=3)
        self.gpu, self.ubuntu = gpu, ubuntu
        self.draw()

    @on(OptionList.OptionSelected, "#splits")
    def apply(self) -> None:
        if not self.state or not self.choice:
            return
        same = self.running(self.gpu, self.ubuntu)
        if same and self.basalt_after == bool(self.state["basalt_enabled"]):
            self.notify("This is already your split.")
            return
        command = [self.choice["name"]]
        if self.tweaked:
            command = [str(self.gpu), str(self.ubuntu), f"--basalt={'on' if self.basalt_after else 'off'}"]
        body = Text(f"GPU {self.gpu} GB, Ubuntu {self.ubuntu} GB, Windows about {self.windows(self.gpu, self.ubuntu)} GB\n")
        body.append_text(self.notes())
        if same:
            answers = [("later", "Apply")]
        else:
            body.append("\n\nA restart stops everything in Ubuntu, including anything still running.", "dim")
            answers = [("later", "Apply, I will restart later"), ("reboot", "Apply and restart Windows now")]

        def done(answer: str | None) -> None:
            if answer:
                self.run_command(*command, "--reboot" if answer == "reboot" else "--no-reboot")

        self.push_screen(Ask("Apply this split?", body, answers), done)

    def action_basalt(self) -> None:
        if not self.state or isinstance(self.screen, Ask):
            return
        turn = "off" if self.state["basalt_running"] else "on"
        body = Text("Local models stop working until you turn it on again." if turn == "off" else "It loads a model at the first request.")
        body.append("\nThis also holds after a restart. The split stays the same.", "dim")
        self.push_screen(Ask(f"Turn Basalt {turn}?", body, [("yes", f"Turn {turn}")]),
                         lambda answer: self.run_command("basalt", turn) if answer else None)

    def action_check(self) -> None:
        if not isinstance(self.screen, Ask):
            self.run_command("check")

    def action_update(self) -> None:
        if not isinstance(self.screen, Ask):
            self.run_command("update")
            self.exit("restart")  # the interface itself may be new

    def run_command(self, *args: str) -> None:
        """Runs memsplit in the normal terminal, so it can ask for a password and its messages stay readable."""
        with self.suspend():
            print(f"\n$ memsplit {' '.join(args)}\n", flush=True)
            try:
                subprocess.run([MEMSPLIT, *args], check=False)
                input("\nPress Enter to go back to the menu. ")
            except (KeyboardInterrupt, EOFError):
                pass
        self.refresh_state()


if __name__ == "__main__":
    if MemsplitApp().run() == "restart":
        os.execv(MEMSPLIT, [MEMSPLIT, "ui"])
