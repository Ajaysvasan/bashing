# bashing

A collection of personal shell scripts for everyday terminal work on Linux (Fedora).

This README is the **entry point and index**: what is here, how to install it, and where each
script is documented. The full documentation for each script lives in
[`scripts_docs/`](scripts_docs/), one Markdown file per script.

## Script index

| Script | What it does | Docs | Tests |
|---|---|---|---|
| [`tmx`](tmx) | tmux session manager: project sessions with editor/Claude/Codex windows, save and restore, command history and replay | [scripts_docs/tmx.md](scripts_docs/tmx.md) | [tests/test_tmx.sh](tests/test_tmx.sh) |

## Repository layout

```text
.
├── README.md            this file: introduction and index
├── <script>             the scripts themselves, executable, at the top level
├── scripts_docs/        documentation, one <script>.md per script
│   ├── _template.md     starting point for a new script's docs
│   └── tmx.md
└── tests/               test suites, one test_<script>.sh per script
    └── test_tmx.sh
```

## Installation

Clone the repository, then put the scripts on your `PATH`, either all at once or one by one.

```bash
git clone git@github.com:Ajaysvasan/bashing.git ~/.scripts

# Option A: put the whole folder on PATH (add this line to ~/.bashrc)
export PATH="$HOME/.scripts:$PATH"

# Option B: link only the scripts you want into a folder already on PATH
ln -s ~/.scripts/tmx ~/.local/bin/tmx
```

Every script prints its own help with `<script> --help`. Dependencies are listed in each
script's documentation.

## Running tests

Each script that has tests has a self-contained suite in `tests/`. Run it from the repository
root:

```bash
tests/test_tmx.sh
```

## Adding a new script

1. **The script.** Put it at the top level as `<name>`, with no extension, so it runs like a
   command. Make it executable (`chmod +x <name>`) and start it with `#!/usr/bin/env bash` and
   `set -euo pipefail`.
2. **Help.** Give it a `--help` that lists its commands, flags and examples.
3. **Docs.** Copy [`scripts_docs/_template.md`](scripts_docs/_template.md) to
   `scripts_docs/<name>.md` and fill it in.
4. **Tests (optional but encouraged).** Add `tests/test_<name>.sh`. Keep it self-contained: temp
   directories, and no changes to real user state.
5. **Index.** Add a row to the [script index](#script-index) above, linking the script, its docs
   and its tests.
