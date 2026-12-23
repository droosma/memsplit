# /// script
# requires-python = ">=3.12"
# dependencies = ["textual==8.2.8"]
# ///
"""Drives the interface with a stand-in for the memsplit command."""

import asyncio
import json
import os
import sys
import tempfile
from pathlib import Path

STATE = {
    "version": "0.1.0", "usable": 126, "min_windows": 10, "gpu_min": 4, "gpu_max": 96,
    "gpu_total_mib": 65536, "gpu_used_mib": 2048, "ubuntu_total_mib": 27900, "ubuntu_available_mib": 18000,
    "gpu": 64, "ubuntu": 28, "pending_gpu": None, "pending_ubuntu": None, "basalt_running": 1, "basalt_enabled": 1,
    "presets": [{"name": "balanced", "gpu": 64, "ubuntu": 28}, {"name": "nobasalt", "gpu": 8, "ubuntu": 88}],
    "models": [{"name": "big", "file": "big", "weights": 50.5, "measured": True, "gpu": 64, "ubuntu": 28}],
}


async def main() -> None:
    folder = Path(tempfile.mkdtemp())
    standin = folder / "memsplit"
    standin.write_text(f"#!/bin/sh\ncase $1 in\njson) echo '{json.dumps(STATE)}' ;;\n"
                       "update) echo 'memsplit 9.9.9 is available, you have 0.1.0.' ;;\nesac\n")
    standin.chmod(0o755)
    os.environ["MEMSPLIT_BIN"] = str(standin)
    sys.path.insert(0, str(Path(__file__).parent.parent))
    import tui

    app, ran = tui.MemsplitApp(), []
    app.run_command = lambda *args: ran.append(args)
    async with app.run_test(size=(80, 24)) as pilot:
        await app.workers.wait_for_complete()
        await pilot.pause()
        assert app.choice["name"] == "balanced"
        assert "9.9.9" in str(app.query_one("#now").border_subtitle)
        await pilot.press("down")
        assert (app.gpu, app.ubuntu) == (8, 88)
        await pilot.press("right", "enter")
        await pilot.pause()
        await pilot.press("enter")
        await pilot.pause()
        assert ran == [("12", "88", "--basalt=off", "--no-reboot")], ran
        await pilot.press("u")
        await pilot.pause()
    assert ran[-1] == ("update",) and app.return_value == "restart"
    print("TUI test passed.")


asyncio.run(main())
