# Project guidance

This is a small V CLI/TUI for managing GitHub repository security advisories and
GitLab disclosures stored as confidential labeled issues.

- `src/gsadv.v` contains the CLI entry point. `src/cli.v` parses arguments and
  handles help. `src/cli_actions.v` dispatches repository commands.
- `src/gsadv/` is the reusable `gsadv` module. Keep it independent of the
  terminal application. Return typed values and errors to callers.
- `src/gsadv/tracker.v` handles issue and PR/MR queries, and `src/gsadv/tracker_watch.v`
  records batch polling checkpoints.
- `src/gsadv/repository.v` owns provider/host/project identity and remote detection;
  `src/gsadv/provider.v` dispatches repository operations and exposes supported actions.
- `src/gsadv/github.v` owns GitHub endpoints and all `gh` requests; `src/gsadv/gitlab.v` owns
  GitLab endpoints, disclosure serialization and all `glab` requests.
- `src/tui.v` contains terminal views, navigation and action prompts.
  `src/records.v` adapts typed API results and `src/rows.v` formats rows for both CLI and TUI.
- `src/workflow.v` handles AI, editor and advisory review workflows; `src/gsadv/advisory.v`
  defines the advisory types, editable format parser and source linking.
- `src/prompts/*.txt` hold the AI prompts, embedded with `$embed_file` and filled by
  `render()` in `src/workflow.v` (`{{name}}` placeholders).
- `src/gsadv/sources.v` parses commit/issue/PR inputs and discovers local fix commits.
- `src/gsadv/settings.v` handles project settings and `src/settings.v` draws
  the settings screen. `src/gsadv/reports.v` finds and classifies `REPORT.md`
  files and `src/reports.v` formats them for the terminal.
- `README.md` documents usage and includes design notes. Check the source for
  current behavior; design notes may describe ideas that are not implemented.
- The CLI name and default Makefile binary are `gsadv`; `BIN` is overridable.
  Configuration uses `GSADV_*` environment variables with legacy `GHADV_*` aliases,
  then `.gsadv.ini`, then `git config gsadv.*`. Keep those
  interfaces stable unless a change is requested.

## Development

- Keep changes focused and follow the existing V style. Prefer standard-library
  APIs and the existing helpers over new dependencies or abstractions.
- Use `gh` for GitHub and `glab` for GitLab authentication and API requests. Pass arguments as arrays;
  reserve shell execution for intentionally configurable commands such as
  `$EDITOR` and `GSADV_AI`.
- Keep endpoints and payload handling in the provider's file; CLI, TUI and workflow
  code should call the repository-scoped methods. Keep GitLab issue state and visibility
  separate; editing, closing or reopening must not change confidentiality.
- Preserve the editable advisory format, abort behavior, and review workflow.
- Update the README when changing commands, configuration, or user-visible behavior.

## Validation

Build the shared module with `v -o gsadv src`. For a local smoke check without replacing the
existing executable, build into a temporary directory and run help:

```sh
build_dir=$(mktemp -d)
v -o "$build_dir/gsadv" src
"$build_dir/gsadv" --help
```

Check the API as an independent consumer with
`v -path "src|@vlib|@vmodules" test test/api_test.v`.
Run the focused source parsing and linking tests with `v test src/gsadv_test.v`.
For behavior changes, use focused checks or tests covering the affected logic.
Use a stub `gh` executable on `PATH`
when testing API interactions; routine validation should not mutate real advisories.
`v test src` also covers provider identity, GitLab formatting, recovery and TUI behavior.
Run `python3 test/gitlab_smoke.py /path/to/temporary/gsadv` for offline end-to-end checks
with stub `gh` and `glab` executables, including a POSIX pseudo-terminal smoke test.
