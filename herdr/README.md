# Herdr Setup

Personal configuration for the [Herdr](https://herdr.dev) desktop app.

## Prerequisites

- Herdr app (macOS releases require Apple Silicon)
- **RecMonoLinear Nerd Font** (same font as the Ghostty config)

## Install

```bash
# Symlinks into ~/.config/herdr-app (or $HERDR_APP_HOME); handled by install.sh
./install.sh
```

On Windows, `install.ps1` copies the files by default, or links them with
`-Symlink`.

## Files

| File | What it configures |
| --- | --- |
| `keys.json` | Key bindings. Ghostty-style `Ctrl-Shift-d/s` splits and `Ctrl-Shift-h/j/k/l` navigation, `Cmd-Ctrl-Arrow` resizes panes by 20px, `Ctrl-,` / `Ctrl-.` type full-width punctuation |
| `settings.json` | RecMonoLinear Nerd Font 16, line height 1.1, Option as Alt, dark appearance, Vesper theme |
| `themes/vesper.json` | Vesper colors, matching Ghostty's theme |
| `layouts/my-main.json` | Clone of the shipped `main` layout: borderless panes without headers, no gaps, terminal padding `[6, 10]`, sidebar hidden by default |

Only personal files are tracked. Herdr rewrites its shipped layouts, mods and
type files on every start, and keeps clicks (sizes, shown panels, theme picks)
in `layouts/.state/`, so none of those belong here.

## Notes

- Herdr's Settings screen writes `settings.json`, so changes made there show
  up as diffs in this repository.
- After installing on a new machine, pick the layout with `layout.switch`
  (`Cmd-Shift-L`) or `herdr-app do layout.switch --name my-main`.
- An edit to `keys.json` stops Herdr from upgrading it, so new default
  shortcuts from later releases must be added by hand.
