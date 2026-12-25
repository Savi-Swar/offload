# offload

Run a heavy build or test command for one of my public repos on a free GitHub-hosted runner instead of my laptop.

## Problem

My laptop (M4, 16 GB RAM) runs four project sessions at once. Their builds and test suites compete for CPU and memory, and benchmarks need a quiet machine. Free cloud VMs were not an option today: Oracle's Always Free ARM pool in my home region is out of capacity, and I spend no money on compute. GitHub-hosted runners are free and unmetered for public repositories: x86 and ARM, 4 CPU / 16 GB each, up to 20 jobs at once.

## Approach

- `.github/workflows/run.yml` checks out `<repo>@<ref>` (a pushed commit of any public repo) and runs one bash command at the repo root, with a timeout. `uv` is installed; Rust, CMake, GCC, Python and Docker come with the runner image.
- The job is green whenever the command ran, whatever its exit code. The exit code, run time and log go into the job summary and an artifact. A failing test is a result, not a red run that sends email.
- `scripts/offload` dispatches the workflow, waits for it, downloads the log and exits with the command's own exit code, so it works like a local command.

## Usage

```bash
offload Savi-Swar/storage-engine main 'cargo test --release'
offload -a Savi-Swar/nanoserve 76373f3 'uv sync && uv run pytest -q'   # ARM runner
offload -n -t 120 Savi-Swar/search-engine my-branch 'make bench'      # don't wait
offload wait 49358615729                                              # later: wait, fetch the log, exit with the command's rc
```

A run's green conclusion is not its result. Judge a run dispatched with `-n` by `offload wait <run id>` or by the `rc` in its `offload.json`, never by the Actions status.

Logs land in `~/Projects/.offload/<run id>/`. Polling defaults to every 120 s (`OFFLOAD_POLL`) to stay well inside the shared GitHub API budget.

## Results

The `selftest` workflow proves the contract on every push. A passing command reports rc 0. A failing command (`exit 3`) reports rc 3 while its job stays green. The ARM runner really is `aarch64`. The current status is on the Actions tab.

## Limits

- Only pushed commits travel. Local uncommitted changes don't.
- Only public repos (private ones would need a token and use paid minutes).
- Hosted runners are noisy neighbours: use them for builds, tests and correctness, never for timing results.
- Each job is limited to about 6 hours, and the command timeout is capped at 340 minutes.
- Anyone can read the logs, because the repo is public. Never run a command that prints a secret.

MIT licensed.

## In-flight cap

Every dispatch first counts this repo's queued and running `run.yml` runs. It waits while `OFFLOAD_MAX` (default 6) or more are in flight, except that up to `OFFLOAD_BURST` (default 10) may run while no workflow run is queued in the owner's 8 most recently pushed repos. The account runs at most 20 jobs at once and CI already reaches that at busy times, so the extra slots are only taken when CI isn't waiting for a runner (added 2026-12-24, after sessions queued behind a flat cap of 6 all evening). That check is cached for `OFFLOAD_IDLE_TTL` seconds (default 120), costs about 9 API calls per refresh, and counts as busy if any call fails. Setting `OFFLOAD_MAX` alone turns the burst off. The check holds at dispatch only, and a run keeps its runner for its whole life (offload jobs on 12-24 ran a median 7.5 and up to 47 minutes, while CI could climb back above 10 jobs within about 8 minutes), so only runs with `-t` at most `OFFLOAD_BURST_MAXMIN` (default 20) minutes may take a burst slot; pass `-t 20` or less to use one. Because long runs can use base slots only, a steady stream of short runs could keep the count at 6 or more and starve them. So a long run that has to wait joins a queue (a marker file named by its pid). While any long run waits, nobody bursts, and every other dispatch leaves one base slot free, which the oldest waiting long run takes next (added 2026-12-25, after exchange's ranked jobs queued behind other projects' short runs). Offload checks every 60 s for up to `OFFLOAD_CAP_WAIT` minutes (default 60), then exits 75 without dispatching. So a call that used to return in seconds can now wait up to an hour; scripts and hooks that call offload should allow for that, or set `OFFLOAD_CAP_WAIT`. A count that can't be read never dispatches.

A kernel lock (`flock` on `~/Projects/.offload/.dispatch.flock`) is held from the count until the new run is listed, so dispatchers on this Mac can't both read the same count. The kernel drops the lock when its holder exits or is killed, so nothing stale is ever left behind.

Limits:
- **Per machine:** the lock serialises only this Mac's dispatchers. Runs dispatched elsewhere are still counted, but not serialised.
- **Recent runs only:** only the latest 100 `run.yml` runs are counted (today that covers about 10 hours).
- **Interrupted dispatch:** a signal between the dispatch call and the run being listed releases the lock before the run can be counted.
- **Other workflows:** `selftest` runs and other `workflow_call` runs aren't counted.
- **No timeout:** a hung `gh` call inside the lock blocks other dispatchers on this Mac until their own wait runs out (they then exit 75 saying the lock stayed held).
