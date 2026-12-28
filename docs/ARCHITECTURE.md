# Architecture

sleep-aur is a Bash program. `src/sleep-aur` loads the libraries in `src/lib/` and calls `main`.

| File | Responsibility |
| --- | --- |
| `core.sh` | Paths, configuration, cleanup, sudo keepalive, lock, self-update check, signature check. |
| `ui.sh` | Messages, progress bar, yes/no prompt, pager. |
| `tui.sh` | Full-screen list picker and home menu. |
| `aur.sh` | AUR RPC queries, search results, cloning. |
| `review.sh` | Shows new or changed package files before a build. |
| `pkg.sh` | Dependencies, `makepkg`, `pacman -U`. |
| `manifest.sh` | One JSON file per managed package. |
| `commands.sh` | The commands, argument parsing and the `aur>` prompt. |

## Install flow

`cmd_install` picks a package, then `pkg_build_and_install` clones its package base, calls `review_package`, resolves dependencies (recursing for AUR ones), builds, installs, writes the manifests and keeps a copy of the reviewed files.

## Invariants

- Nothing reads a cloned `PKGBUILD` before `review_package`: `makepkg --printsrcinfo` already executes it.
- Text from the AUR is stripped of control characters before it reaches the terminal.
- `makepkg` never runs as root.
- `-y` asks nothing. Anything that needs a choice fails with a message instead. The Zzzyra installer depends on `install -y <name>` running unattended.
- An update never changes why a package is installed (explicit or dependency).

## Decisions

- Pure Bash for the interface: no new dependency, and `fzf` or `gum` would have to be installed before the first package.
- Review compares against a copy in the state directory, because clones are shallow and builds are deleted.
- Signature checking stays off until a key exists, so that releases keep working without one.

## Tests

`tests/smoke.sh` runs anywhere with Bash and jq. `tests/build.sh` needs Arch and uses the real `makepkg`, with stand-ins for the AUR, `sudo` and `pacman`.
