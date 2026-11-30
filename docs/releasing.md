# Releasing

Publishing to PyPI is triggered by creating a GitHub release, and it cannot be undone.
Before tagging, the checks below must all pass. CI covers the first two on every push;
the third needs a machine with an O3DE editor and is the only thing that has ever caught
the bugs that matter.

## 1. Static and mocked (CI)

```bash
ruff check src/ tests/
ruff format --check src/ tests/
mypy src/
pytest
```

## 2. Generated scripts against the reflected `azlmbr` surface (CI)

`tests/test_editor_scripts.py` runs the Python each editor tool sends to the editor
against a stub built from the editor's own reflection dump. It fails on any bus event,
function or class the editor does not reflect, on the wrong call type, and on a reflected
function called with the wrong number of arguments. This is part
of `pytest`, so it runs in CI, but the surface file has to match the engine you support:

```bash
python scripts/extract-azlmbr-surface.py <project>/user/python_symbols/azlmbr tests/data/azlmbr_surface.json
```

Regenerate it from a project the target engine version has opened, and commit the
result, whenever the supported O3DE version changes.

## 3. Live editor gate (required)

Every editor tool is socket-mocked in CI. The mocked tests cannot tell whether a tool
does what it claims: three tools reported success for months while calling bus events
that do not exist, and one crashed the editor. All of that was found in the first ten
minutes of running the live suite. Do not tag a release without it.

You need a project with the AiCompanion gem enabled and built for the engine under test,
and a level in it. The launcher runs an isolated editor on its own display and ports
(`:98`, 4620 and 45654 by default), so an editor you already have open is not touched.

```bash
export O3DE_SANDBOX_PROJECT=/path/to/ProjectWithAiCompanion
export O3DE_SANDBOX_ENGINE=/opt/O3DE/26.10.0      # default

scripts/live-sandbox.sh gate
```

`gate` is the whole check in one command. It runs the suite twice, each time against a
freshly started editor that it stops again, whatever happens:

1. **Normal editor.** Every test in `tests/test_live_editor.py` except the secure-mode
   class.
2. **Secure-mode editor** (`AI_COMPANION_SECURE_MODE=1`). The `TestLiveSecureMode` class:
   the gem refuses editor Python there, so every script-sending tool must fail with code
   `secure_mode` and every tool served by a native request type must still work.

It exits non-zero when either run fails, when a sandbox does not come up, or when the
editor is no longer running after a suite (a crash on the last test would otherwise
pass). It refuses to start on top of a sandbox that is still up or a port or display in
use. On a machine that can hold only one editor, set `O3DE_SANDBOX_EXCLUSIVE=1` (and
`O3DE_SANDBOX_WAIT=<seconds>` to wait for the other one to exit). Logs for each run
stay under `$XDG_RUNTIME_DIR/o3de-live-sandbox/normal` and `.../secure`.

Expected result: `== live gate: passed (normal and secure) ==`. A test that fails with
`editor_unavailable` partway through means the editor crashed; the core dump and
`Editor.log` under `<project>/user/log/` say why.

To work on one failure, drive the steps yourself; arguments after `test` go to pytest:

```bash
scripts/live-sandbox.sh up      # Xvfb, AssetProcessor, Editor, opens DefaultLevel
scripts/live-sandbox.sh test -k TestLiveTransform
scripts/live-sandbox.sh down
```

Set `O3DE_SANDBOX_SECURE=1` for `up` to get the secure-mode editor; `test` then runs
the secure-mode class.

### Running the gate from GitHub

`.github/workflows/live.yml` runs the same `gate` command on a self-hosted runner
labelled `o3de`, started by hand from the Actions tab (`workflow_dispatch`). It needs a
runner on a machine that has the engine, a GPU and the project, with the repository
variables `O3DE_SANDBOX_PROJECT` and `O3DE_SANDBOX_ENGINE` set. Until such a runner is
registered the workflow stays queued, and the local `gate` run is the gate.

The workflow has no `pull_request` or `push` trigger and must not gain one: this
repository is public, and a self-hosted runner that builds pull requests runs strangers'
code on the machine that hosts it.

When a tool gains a new editor-side code path, add a live test for it in the same
change. The mocked test proves the tool dispatches; only the live test proves it works.
A live test must fail when the tool fails: a test that only checks the result "if it
succeeded" passed for months while `tail_log` read the wrong directory on every project.

Run the suite against the AiCompanion gem version this release pairs with (the native and
animation tools depend on it), and note that version in the release notes.

## 4. Documentation audit (manual, required)

Docs drift tool by tool between releases, and a release ships them to PyPI and to every
user. Before tagging, reconcile every document with the code, not with the previous docs:

- `README.md` (also the PyPI page), `CLAUDE.md` and `AGENTS.md`: tool counts per
  category, category lists, conventions, the error-handling and entity-id guidance.
- `docs/tool-reference.md`: every registered tool has a section and every parameter,
  type and required/optional marker matches the code. This part is mechanical; compare
  against `mcp._tool_manager.list_tools()`.
- `docs/architecture.md`: the Mermaid diagram (every module, every edge, every native
  request type it names) and the module table.
- `docs/recipes.md`, `docs/components.md`, every walkthrough in `examples/` and the
  skill under `skills/`: any tool call, bus call or sample output they show must match
  what the code does today. Check bus calls against `tests/data/azlmbr_surface.json`.

Fix what the audit finds before tagging. Where a document describes the intended
behavior and the code is wrong, fix the code.

## 5. Tag

Update `CHANGELOG.md` (move Unreleased into a version section), bump the version in
`pyproject.toml`, and create the GitHub release. The publish workflow does the rest.
