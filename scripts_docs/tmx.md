# tmx — tmux session manager

[← Back to the script index](../README.md)

**Script:** [`tmx`](../tmx) · **Tests:** [`tests/test_tmx.sh`](../tests/test_tmx.sh)

`tmx` is a single Bash script for creating, saving, restoring and replaying tmux workspaces: an
editor, Claude Code and Codex in a predictable layout, rooted at a project directory.

```bash
tmx start session atlas ~/work/atlas --editor --dashboard --claude
tmx save atlas            # remember windows, panes, layouts, programs
tmx kill atlas            # ...reboot...
tmx restore atlas         # rebuild it, resuming the same Claude conversation
tmx last~3                # replay your last three session commands
```

## Contents

- [Installation](#installation)
- [Dependencies](#dependencies)
- [Command reference](#command-reference)
- [Session flags](#session-flags)
- [History and replay](#history-and-replay)
- [Save and restore](#save-and-restore)
- [Files and configuration](#files-and-configuration)
- [Exit codes](#exit-codes)
- [Testing](#testing)
- [Known limitations](#known-limitations)
- [Design decisions and deviations](#design-decisions-and-deviations)

## Installation

Follow the [repository installation steps](../README.md#installation), or link just this script:

```bash
chmod +x ~/.scripts/tmx
ln -s ~/.scripts/tmx ~/.local/bin/tmx     # any directory on your PATH works
tmx help
```

On the first run, `tmx` creates its config and state directories (see [Files](#files-and-configuration)).

## Dependencies

| Program | Needed for | Fedora package |
|---|---|---|
| bash ≥ 4.4 | everything | `bash` |
| tmux ≥ 3.1 (tested with 3.8) | every session command | `tmux` |
| jq ≥ 1.6 | history, `last`, `save`, `restore` (`start` still works without it, but is not recorded) | `jq` |
| flock | locking history and saved configurations | `util-linux` |
| ps, pgrep | detecting programs running in panes for `save` | `procps-ng` |
| claude, codex | only for the `--claude*` / `--codex*` flags | — |
| a browser | only for `tmx browser` | — |

`tmx` checks for each dependency before it is needed and prints the install command if one is
missing. Linux only: `save` reads `/proc` to see what runs in each pane.

## Command reference

Run `tmx help` for an overview, or `tmx help <command>` / `tmx <command> --help` for details.

| Command | What it does |
|---|---|
| `tmx start [session] <name> <root_path> [flags]` | Create a session rooted at `<root_path>` and attach to it. If it is already running, attach instead. The word `session` is optional. |
| `tmx make-session <project_name> <parent_path> [flags]` | Create `<parent_path>/<project_name>` and start a session there. |
| `tmx list` (alias `ls`) | Table of running sessions: name, root, windows, panes, attached/detached, saved? Saved-but-stopped sessions are listed below it. |
| `tmx attach <name>` | Attach to a session. Inside tmux it uses `switch-client`, so nothing is nested. |
| `tmx kill <name> [--force]` | Terminate a session (asks first unless `--force`). |
| `tmx save <name> [--force]` | Save a running session's configuration (asks before overwriting unless `--force`). |
| `tmx restore <name> [--detach]` | Rebuild a saved session and attach (or not, with `--detach`). |
| `tmx history [N]` | Show all, or the last N, session commands, newest first. |
| `tmx history clear [--force]` | Delete the history (asks first unless `--force`). |
| `tmx last` | Re-run the most recent session command. |
| `tmx last~N` | Re-run the last N session commands, oldest first. |
| `tmx browser [name] [url...]` | Open a browser detached from the terminal. Default `brave`; also `brave-browser`, `chrome`, `chromium`, `firefox`, or any command. Falls back to the Flatpak. |
| `tmx help [command]` | Help. `tmx -h` and `tmx --help` are aliases. |

### Examples

```bash
# New project directory plus a session with an editor and Codex
tmx make-session forge ~/work --editor --codex

# Open an existing project, working in its src/ folder, with a dashboard
tmx start api ~/work/api --code src --editor --dashboard --claude-resume

# Paths with spaces are fine
tmx start notes "$HOME/My Notes"

# From inside tmux: switches your client instead of nesting
tmx attach atlas

# Open Chrome on a URL
tmx browser chrome https://github.com
```

`make-session` refuses to create anything if `<parent_path>/<project_name>` already exists (as a
directory or a file), if a tmux session with that name is running, or if a saved configuration has
that name. It lists every collision and suggests what to run instead.

## Session flags

Used by `start` and `make-session`:

| Flag | Effect |
|---|---|
| `--code <dir>` | Working directory for every pane. Default: `<root_path>`. A relative path is looked up in the current directory first, then in `<root_path>`. |
| `--editor` | Window `editor` running the editor (`vim .` by default). |
| `--claude` | Window `claude` running Claude Code. |
| `--claude-resume` | Same, running `claude --resume` (conversation picker). |
| `--codex` | Window `codex` running Codex. |
| `--codex-resume` | Same, running `codex resume` (session picker). |
| `--dashboard` | Window `dashboard` split into three shells: full-height left, right side split top/bottom. |

Each tool gets its own full-size, unsplit window; only the dashboard window is split. Windows
are created in the order editor → claude → codex → dashboard, and you land on the first one.
With no flags you get a single shell window.

```text
tmx start atlas ~/work/atlas --editor --claude --dashboard

 window 1: editor     window 2: claude     window 3: dashboard
 ┌──────────────┐     ┌──────────────┐     ┌──────┬───────┐
 │   vim .      │     │   claude     │     │      │ shell │
 │              │     │              │     │shell ├───────┤
 │              │     │              │     │      │ shell │
 └──────────────┘     └──────────────┘     └──────┴───────┘
```
`--claude` cannot be combined with `--claude-resume`, and `--codex` cannot be combined with
`--codex-resume`.

Programs are typed into each pane's own shell. Your shell aliases therefore apply (for example
`vim` → `nvim`), and you get the shell back when the program exits.

## History and replay

- Successful `start`, `make-session` and `restore` commands are recorded. Commands that fail,
  viewing or clearing history, `save`, `kill`, and replays through `last` are **not** recorded.
  Running the same command twice in a row records it once.
- `tmx history` shows an index (1 = newest), a timestamp and the command exactly as typed,
  shell-quoted so it can be copied.
- Each entry also stores a *replay* form with absolute paths, so `tmx last` works from any
  directory. Arguments are stored as JSON arrays and replayed as argument lists, never through
  `eval`. Spaces, quotes, `$`, `*` and similar characters are preserved byte for byte.
- `tmx last~N` creates every session in the background, then attaches to the last one. If one
  replay fails (for example, its directory was deleted), the others still run and `tmx` exits 1.
- The history is capped at `history_limit` entries (default 1000); the oldest are dropped.
- Appends and trims are done under an exclusive `flock`, so concurrent `tmx` processes never
  lose or corrupt entries. Lines that are corrupted anyway are skipped with a warning.

## Save and restore

`tmx save <name>` writes `~/.local/state/tmx/sessions/<name>.json` with:

- session name, project root, editor, creation/modification timestamps;
- the original creation command (when tmx created the session);
- every window: name (and whether tmux was auto-naming it), size, layout string, and which window
  is selected;
- every pane: index, working directory, position, size, which pane is selected, the program
  running in it, and what to launch on restore;
- Claude Code and Codex panes with their mode (new or resume) and **conversation id**.

What gets relaunched on restore:

| Pane | Restored as |
|---|---|
| Editor, Claude or Codex pane created by tmx | The same program. tmx tags these panes when it creates them. |
| Claude Code / Codex started by hand | Detected from the process and treated like the above. |
| Other program in `restorable_commands` (config) | Relaunched with its exact arguments, read from `/proc/<pid>/cmdline`. |
| Anything else, or an idle shell | A shell in the same directory. `save` prints a note for each such program. |

How conversations are resumed:

- **Claude Code:** the id comes from `~/.claude/sessions/<pid>.json` (or `$CLAUDE_CONFIG_DIR`),
  which Claude Code keeps for every running process. Restore runs `claude --resume <id>` if that
  conversation's transcript still exists.
- **Codex:** the id comes from the `~/.codex/sessions/**/rollout-*-<id>.jsonl` file the running
  process keeps open (or `$CODEX_HOME`), or from `codex resume <id>` on its command line. Restore
  runs `codex resume <id>` if that rollout file still exists.
- With no usable id, the pane opens as configured: a new conversation, or the picker for
  `--claude-resume` / `--codex-resume`. tmx never guesses "the most recent" conversation, because
  that could resume an unrelated one.

`tmx restore <name>`:

1. Validates the file: JSON, schema version, and that the name inside matches.
2. Checks directories and programs. A missing pane directory falls back to the project root, and a
   missing program falls back to a shell, each with a warning. A missing project root is an error.
3. Creates the session, windows and panes, and applies each saved layout at its saved size. An
   invalid layout falls back to `tiled` with a warning.
4. Launches the programs, selects the saved window and pane, and attaches or switches to the
   session (unless you pass `--detach`).

If the session is already running, restore attaches to it instead of creating a duplicate. If
building fails partway (or you press Ctrl-C), the partly built session is removed by its tmux
session id, so no other session can be affected.

> `save` stores **configuration, not process state**. Unsaved editor buffers, scrollback, shell
> history, environment variables and in-memory program state are not preserved.

## Files and configuration

`tmx` follows the XDG Base Directory spec and honours `$XDG_CONFIG_HOME` / `$XDG_STATE_HOME`.

```text
~/.config/tmx/
└── config.json             settings (created with defaults on first run)
~/.local/state/tmx/          mode 700
├── history.jsonl           one JSON object per line, mode 600
├── .lock                   flock file
└── sessions/               mode 700
    └── <name>.json         saved configurations, mode 600
```

`config.json`:

```json
{
  "editor": "vim",
  "default_browser": "brave",
  "history_limit": 1000,
  "restorable_commands": ["vim", "nvim", "vi", "nano", "emacs", "hx", "micro", "claude", "codex",
                          "htop", "btop", "top", "lazygit", "tig", "less", "man"]
}
```

The `TMX_EDITOR` environment variable overrides `editor`.

Safety details:

- **Atomic writes.** Every write goes to a temp file in the same directory, is flushed with
  `fsync`, then `rename`d into place. A crash leaves either the old file or the new one, never
  half of each.
- **Safe file names.** Saved-file names are derived from session names by %-encoding every byte
  outside `[A-Za-z0-9_-]` (`a/b c` → `a%2Fb%20c.json`). A session name can't escape the sessions
  directory or collide with another name.
- **Exact targeting.** Sessions are looked up by exact name, then always targeted by tmux id
  (`$3`, `@5`, `%12`). tmux's prefix matching can't hit the wrong session, and nothing assumes
  `base-index`.
- **Environment knobs** (scripting and tests): `TMX_NO_ATTACH=1` creates or restores sessions
  without attaching, and `TMX_NO_RECORD=1` skips history.

## Exit codes

| Code | Meaning |
|---|---|
| 0 | Success (including "already running, attached"). |
| 1 | Failure, or you answered "no" to a confirmation. |
| 2 | Invalid usage: unknown command or flag, or a missing or invalid argument. |

## Testing

```bash
tests/test_tmx.sh        # from the repository root; see ../tests/test_tmx.sh
```

The suite runs about 180 checks on a **private tmux server** with private config, state, Claude and
Codex directories. It uses fake `claude`, `codex`, editor and `htop` programs, so your real
sessions and conversations are never touched. A small Python pty helper acts as a real terminal
client for the attach and inside-tmux tests. It covers:

- help output, and invalid arguments and flags with their exit codes;
- nonexistent and duplicate sessions, and every `make-session` collision;
- empty history and invalid indices;
- paths containing spaces, quotes, `$` and `*`;
- missing applications and directories;
- corrupted, malformed and renamed saved files;
- invalid layouts, and cleanup after a failed restore;
- path traversal in session names;
- multiple windows with custom layouts, and the selected window/pane;
- Claude and Codex conversation resume;
- concurrent history writes and trimming, and file permissions;
- `last` / `last~N` replay;
- running from inside tmux (switch-client, no nesting), and non-blocking replay with a final attach.

Requirements for the tests: `tmux`, `jq`, `flock`, `python3`.

## Known limitations

- **Linux only.** Detection uses `/proc`. Tested on Fedora with tmux 3.8 and jq 1.8.
- **Codex conversation ids** are read from the rollout file the running Codex process keeps open.
  This was verified with a stand-in program that behaves that way, not against a live Codex
  conversation. If a Codex version stops keeping that file open, the id is not found and restore
  falls back to `codex` / `codex resume` (picker).
- Programs are relaunched by typing their command into the pane's shell, after the shell starts.
  Shell aliases therefore apply, and a broken shell startup file affects them.
- **Window indexes** are not preserved: windows are recreated in the same order, at the next free
  indexes.
- **Panes running a nested tmux, ssh, or any program outside `restorable_commands`** come back as
  shells in the same directory.
- Session names, paths and window names containing **newlines** are not supported.
- **History migration.** Version 1 of tmx stored history in plain text at
  `~/.local/state/tmx/history`. That format is not migrated; tmx now uses `history.jsonl`.

## Design decisions and deviations

- **`start` on a running session.** Re-running `tmx start` for a session that is already running
  attaches to it and is still recorded in history, so `tmx last` reflects what you actually ran.
- **`restore` is recorded too** (as `restore <name> [--detach]`), so `last` can replay it.
- **`make-session` also treats an existing saved configuration** with the same name as a collision.
- **`history clear` accepts `--force`**, for consistency with `kill` and `save`.
- **Confirmations read standard input**, so `printf 'y\n' | tmx kill atlas` works in scripts. With
  no input the answer is "no".
- **Additions:** `tmx list` also shows saved sessions that are not running, and there is
  `tmx version`.
