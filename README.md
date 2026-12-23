# memsplit

Divide the memory of an NVIDIA RTX Spark (N1X) laptop between the GPU, Ubuntu (WSL) and Windows, from Ubuntu.

![The memsplit interface](docs/screenshot.png)

The GPU size is the same firmware setting as the slider in the NVIDIA app. The Ubuntu size is the `memory=` line in `.wslconfig`. Both take effect after a Windows restart.

**Not tested yet:** version 0.1.0 has not written the GPU size on a real machine. Run `memsplit check` before your first switch: it only reads the setting, and should show the size you have now. If a switch goes wrong, the slider in the NVIDIA app changes the same setting.

## Install

You need Windows 11 with Ubuntu in WSL, a `memory=<number>GB` line under `[wsl2]` in `.wslconfig`, and [uv](https://docs.astral.sh/uv/) for the full-screen interface. The defaults are for a machine with 128 GB.

Download `memsplit.tar.gz` from the [latest release](https://github.com/droosma/memsplit/releases/latest), then in Ubuntu:

```bash
tar -xzf memsplit.tar.gz
./memsplit/install.sh
```

Or download it with the GitHub CLI, which also works while this repository is private:

```bash
gh release download --repo droosma/memsplit --pattern memsplit.tar.gz
```

## Update

```bash
memsplit update
```

This installs the newest release and keeps your settings. The interface tells you when there is a new version; press `u` to install it.

## Use

```bash
memsplit ui               # pick a split in a full-screen interface
memsplit                  # show the current split, presets and models
memsplit ubuntu           # switch to a preset
memsplit 72 26            # GPU 72 GB, Ubuntu 26 GB, Windows the rest
memsplit check            # read the exact setting from the firmware
memsplit help             # everything else
```

Add `--dry-run` to see what would change. Windows asks for administrator approval when the GPU size changes.

If you run local models with a `basalt` service, `memsplit <model>` makes the GPU big enough for that model, `memsplit nobasalt` turns the service off and gives most memory to Ubuntu, and `memsplit basalt off|on` only stops or starts it.

## Settings

Your own presets and other settings go in `~/.config/memsplit/config`. For example:

```bash
PRESETS[mine]="72 26"
ORDER=(gpu balanced ubuntu nobasalt mine)
```

## Uninstall

```bash
rm -r ~/.local/bin/memsplit ~/.local/share/memsplit ~/.config/memsplit
```

Also delete `%LOCALAPPDATA%\memsplit` in Windows. The split stays as you last set it.

## Make a release

Change `VERSION` in `memsplit`, commit, and push a tag with the same number. GitHub Actions runs the tests and publishes the release.

```bash
git tag -m v0.2.0 v0.2.0 && git push origin main v0.2.0
```
