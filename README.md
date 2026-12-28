# venule-python

Python for [Venule](https://github.com/venule-editor/venule).

```sh
ven plugin add venule-editor/venule-plugin-python
```

It brings colours for Python, a language server for completion, problems and jumping around, formatting, and these commands:

| Keys | What they do |
| --- | --- |
| `Space a k` | check the whole project with Ruff, also the files that are not open. `]d` goes to the next problem, `Space d` lists them, `Space o` shows all of them as text |
| `Space a x` | fix what Ruff can in this file, and sort its imports |
| `Space a f` | format, with Black if the project's environment has it, or else with Ruff |
| `Space a h` | explain a rule such as `F401`. After a check it suggests the one on this line |
| `Space a e` | run this file. One in a package runs as a module, so that its imports work |
| `Space a c` | add, remove and update packages, with uv, Poetry or pip, whichever the project uses |
| `Space a j` | go from the code to its tests and back, or start a file with tests |

To run tests with `Space a t`, add [venule-plugin-test](https://github.com/venule-editor/venule-plugin-test). For snippets such as `def` and `class` there is [venule-plugin-snippets](https://github.com/venule-editor/venule-plugin-snippets).

## What it needs

```sh
uv tool install basedpyright
uv tool install ruff
```

Programs in `.venv` or `venv` in the project come first. For the packages of a workspace, whose `.venv` is further up, the commands take the programs that are installed for everything.

## Language server

[basedpyright](https://docs.basedpyright.com) is the default. It and ty find the packages in `.venv` by themselves. Another one is a setting in `~/.config/venule/config.toml`:

```toml
[plugins.venule-python]
server = "ty"           # or "pyright", or "off"
```

pyright only knows the packages in `.venv` if `pyproject.toml` says so:

```toml
[tool.pyright]
venvPath = "."
venv = ".venv"
```

basedpyright is as strict here as pyright is, not as strict as it would be on its own. `[tool.basedpyright]` in `pyproject.toml` has the last word. To change it for all projects:

```toml
[plugins.venule-python.servers.basedpyright]
settings = { basedpyright = { analysis = { typeCheckingMode = "recommended" } } }
```

## Settings

```toml
[plugins.venule-python]
check = "ruff mypy"     # what Space a k runs: one or more of ruff, mypy, ty, basedpyright and pyright
```

They run side by side, and each shows up to 1000 problems. basedpyright is stricter there than while you write, unless `pyproject.toml` sets its `typeCheckingMode`.

Shortcuts can be changed too, see [Plugins](https://github.com/venule-editor/venule/blob/main/docs/plugins.md#your-settings).

A new file gets four spaces per step in a Venule newer than 28 December 2026. In older ones it gets two until a line is indented by hand.

## Work on it

```sh
ven plugin add ~/code/venule-plugin-python     # links your folder
ven plugin test ~/code/venule-plugin-python    # runs the tests, no Python needed
```
