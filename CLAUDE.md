# offload

Runs one command for a public repo on a free GitHub-hosted runner. See README.md.

- Run: `scripts/offload [-a] [-t MIN] [-n] <owner/repo> <ref> <cmd>` (also installed as ~/Projects/bin/offload)
- Test: push; the `selftest` workflow checks rc 0, rc 3 with a green job, and the ARM runner
- Lint: actionlint (in selftest); `zsh -n scripts/offload`; `zsh tests/cap_test.zsh` (cap gate, stub gh)
- Cap: offload waits while OFFLOAD_MAX (6) run.yml runs are queued/running (up to OFFLOAD_BURST, 10, while no CI run is queued in the owner's 8 latest-pushed repos; cached OFFLOAD_IDLE_TTL s, fails closed; only runs with -t ≤ OFFLOAD_BURST_MAXMIN, 20; a waiting long run queues in ~/Projects/.offload/.long-wait/<pid>, and while one waits nobody bursts and others leave it one base slot), under a kernel flock (~/Projects/.offload/.dispatch.flock; no stale state); exits 75 after OFFLOAD_CAP_WAIT minutes
- Architecture: `.github/workflows/run.yml` (workflow_dispatch + workflow_call) does the work; the helper dispatches, waits, downloads the artifact, and exits with the command's rc.
- Rules: the run job must stay green whatever the command's rc (red runs email Savi). Never pass secrets; logs are public. Not for timing measurements.
