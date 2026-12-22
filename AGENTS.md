# AGENTS.md

Workflow instructions for AI coding agents (and humans) working in this repo. Project context and architecture notes are in [CLAUDE.md](CLAUDE.md).

---

## Workflow

### Tracking work

Open work is tracked in [GitHub issues](https://github.com/majorgreys/centipede/issues). File an issue for work you discover but don't do.

Tahir's own agents: tasks are kept with the `bd` command; `sifu brief` prints the rules.

### Before you push

```bash
make test        # app unit tests (needs the "Centipede Dev" identity, or ADHOC_SIGNING=1)
make kit-test    # CentipedeKit package tests
```

CI (`.github/workflows/ci.yml`) builds the Swift packages, runs their fast suites and `make test ADHOC_SIGNING=1` on every push and pull request to `main`.

Don't run `make ui-shots` unattended: the XCUITests take over the screen and pointer.

### Commits

Conventional commits: `type(scope): description`, e.g. `fix(app): survive a MenuBarAgent
restart`. Types: feat, fix, refactor, test, docs, build, chore. Reference a pull request or
issue as `(#N)` when there is one.

### Pull requests

Branch from `main`, keep each PR to one change, and say in the description how you tested it (unit tests, a manual run against a Core, or both).
