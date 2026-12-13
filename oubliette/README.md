# KASM Ubuntu Oubliette — CyVerse VICE

A MESA KASM Ubuntu 24.04 desktop for work with protected data such as PHI. It is a hardening layer over the published MESA KASM images: no `sudo`, clipboard and viewer file transfer off, a watermark that names the CyVerse user, an audit record of the session on the analysis log, and a session that resets after 8 hours. There are two images, one for people and one for people working with AI coding agents on a local model.

This document is for the people who build and run it. Read the next section before anything else.

Using this image does not make a workflow HIPAA compliant. It gives **deterrence, attribution and an audit record**. Containment needs changes to the platform, which are listed in [PLATFORM.md](PLATFORM.md).

## What this image cannot do

On CyVerse VICE as it runs today, an image cannot do any of the following. Each point is a gap that stays open until CyVerse closes it.

1. **Control who can reach the PHI.** Access to a PHI collection is the user's own Data Store permission. It is not tied to this image. The same user can open the same data in any other VICE app, which has a clipboard, a browser and `sudo`, or from a laptop with `gocmd`. Inside Oubliette they can copy it to any collection they can write.
2. **Block network egress.** VICE pods can reach the internet. Removing `curl` and the browsers removes the easy routes; Python, Node, Perl and bash can still open sockets.
3. **Keep a tamper-proof audit log.** The logger, PID 1 and the user are the same UID (1000). The user can stop the logger (which ends the session), write their own lines into the log, or run programs the logger does not see. A user who sets out to defeat the monitor itself has further means that an image cannot close: the same UID can forge the heartbeat the logger writes for PID 1, and can attach to the logger or to PID 1 the way a debugger does (ptrace) where the node's kernel allows it. The fail-secure checks cover a logger that is killed, stopped or stalled, and files put in its way; they do not cover those. The container log is readable by the analysis owner and is saved to their Data Store.
4. **Stop Save & Exit, sharing or Extend.** These are platform features. Save & Exit uploads the working directory to the user's Data Store. A person the analysis is shared with sees the PHI under the owner's watermark. Extend adds 72 hours per click.
5. **Watermark what leaves the screen.** The watermark is drawn by the browser client over the stream. A screenshot taken inside the session does not carry it, and a modified client need not draw it.
6. **End a session.** When the container exits, VICE starts it again in the same analysis, with a fresh home directory and the same working-directory volume. Every "the session ends" below means "the session resets".
7. **Constrain what the user brings.** The user owns the session. They can run a different or modified client, a second Ollama server, or their own Xvnc. Root-owned configuration fixes what the image ships, not what a user starts themselves.

## The two images

| | User | Agent |
| --- | --- | --- |
| Image | `harbor.cyverse.org/vice/mesa-kasm-oubliette:1.0.0-3` | `harbor.cyverse.org/vice/mesa-kasm-oubliette:1.0.0-3-agent` |
| Base, pinned by digest in the [Makefile](Makefile) | `mesa-kasm:latest` (CPU) | `mesa-kasm:gpu` |
| AI agents | none: the agent CLIs, their configs and the MCP servers are removed | Claude Code, Codex and OpenCode in a root-owned prefix, set up for a local model only |
| Model | none | one model baked into the image, served by Ollama on `127.0.0.1:11434` |
| GPU | no | one NVIDIA GPU |
| Built and pushed from | CI ([harbor-oubliette.yml](../.github/workflows/harbor-oubliette.yml)) or any Docker host | the GPU build host only |
| DE tool (name / version) | `mesa-kasm-oubliette` / `1.0.0-3` | `mesa-kasm-oubliette-agent` / `1.0.0-3-agent` |
| DE app | **KASM Ubuntu Oubliette** | **KASM Ubuntu Oubliette (Agent)** |

Uncompressed, as built on the GPU host: the user image is 17.8 GB, the agent image 36.2 GB (the GPU base plus one 6.5 GB model layer).

Both keep from their base: the KasmVNC XFCE desktop on port 6901, the metrics beacon behind the MESA Portal's Usage charts, and the Data Store tools `cyverse-login` and `gocmd`. Both add a Python environment at `/opt/oubliette/venv` (pandas, numpy, scipy, matplotlib, seaborn, scikit-learn, statsmodels, pyarrow, openpyxl), installed from [requirements.lock](requirements.lock) with `pip --require-hashes`. It is first on `PATH` in interactive shells only, so it does not shadow the system `python3` that the desktop startup uses.

Only versioned tags exist. There is no `:latest` or `:agent` tag.

## Controls and how strong each is

Three levels are used below.

- **Enforced** means enforced for the configuration the image ships: the files are root-owned, the session user has no path to root, and the processes the image starts cannot be reconfigured by the user or by the DE app. It does not cover software the user starts themselves (point 7 above).
- **Deterrence** removes the easy route. A determined user can work around it inside the session.
- **Audit** produces a record and prevents nothing. The record is not tamper-proof (point 3 above).

| Control | How | Level |
| --- | --- | --- |
| No root | [`sandbox/mesa-sandbox-lockdown.sh`](../sandbox/mesa-sandbox-lockdown.sh), unmodified, as the last privileged build step: `sudo` purged, no setuid or setgid files, no file capabilities, every password locked. `MESA_SANDBOX=1`. | Enforced |
| Fixed environment | The entrypoint is a static program, `oubliette-init`. It replaces the launch environment with `/etc/oubliette/session-env` (root-owned, written at build) and passes through only `IPLANT_USER`, `IPLANT_EXECUTION_ID`, `REDIRECT_URL`, `NVIDIA_VISIBLE_DEVICES`, `CUDA_VISIBLE_DEVICES` and `OUBLIETTE_MAX_SESSION`. Arguments are dropped. A DE app's environment variables and arguments therefore cannot change `PATH`, `LD_PRELOAD`, the Xvnc command line or the served directory. | Enforced |
| Identity required | Startup refuses to run (exit 64 and a `refusal` audit line) unless `IPLANT_USER` matches `^[A-Za-z0-9._@-]{1,64}$` and `IPLANT_EXECUTION_ID` is empty (it becomes `local`) or matches `^[A-Za-z0-9-]{1,64}$`. | Enforced |
| Clipboard off | Both directions and the primary selection, in [kasmvnc.yaml](kasmvnc.yaml) and again as Xvnc flags (`-SendCutText 0 -AcceptCutText 0 -SendPrimary 0`). `-AllowOverride AcceptPointerEvents` leaves only the pointer adjustable at run time. `vncserver` is started with an explicit `-config` list, so the user-writable `~/.vnc/kasmvnc.yaml` is never read. | Enforced for the Xvnc the image starts |
| Watermark | CyVerse username, execution id and UTC time, tiled across the screen. Xvnc sends the watermark only together with a screen update, so the panel clock shows seconds: a viewer that had just connected was watermarked after 0.6 to 2 s in eight measured connections. On a screen that does not change (the user can remove the clock) a new viewer can stay unmarked until the minute changes. | Deterrence and attribution (point 5) |
| No transfer through the viewer | KasmVNC's `Downloads` directory is deleted from its web root (the base serves `~/Downloads` on the session URL). The upload, audio, microphone, webcam, gamepad, printer and recorder services are not started and their programs are deleted. | Enforced for these paths. It does not cover the network or the Data Store. |
| One viewer | The session is exclusive: a new connection disconnects the old one. | Enforced by Xvnc. A person the analysis is shared with can still connect and take over. |
| Idle viewer | The viewer is disconnected after 15 minutes without keyboard or pointer input. Work keeps running, and reloading the page reconnects. This is not a screen lock. | Deterrence |
| Session length | PID 1 exits non-zero after `OUBLIETTE_MAX_SESSION` seconds (28800, a build arg). The launch environment can only shorten it. The DE time limit does not hold, because of Extend. Jobs longer than 8 hours are interrupted. | Enforced, as a reset (point 6) |
| Fail-secure | The session ends when Xvnc exits, when the audit forwarder exits, is stopped (`SIGSTOP`) or stops writing its heartbeat for 30 s, and when the clipboard tripwire fires. A window-manager exit (XFCE logout or crash) restarts the desktop and does not end the session. | Enforced, as a reset |
| Software removed | Browsers, mail, chat, sync and remote-desktop clients, VS Code, office and media tools, `curl`, `wget`, the ssh client, `gh`, the AWS CLI, `s3fs`, the DuckDB CLI, screenshot tools, git's http/https/ftp helpers, the MESA and iRODS MCP servers, and in the user variant the agent CLIs, the filesystem MCP server and Ollama. [remove-apps.sh](remove-apps.sh) removes each item and fails the build if one is left. | Deterrence |
| Package fetchers offline | pip, npm, conda, Go, RubyGems and git are pointed offline in root-owned files ([offline/](offline)). A user can override most of them with an environment variable or a flag. | Deterrence |
| Session and viewer record | Session start and stop with the reason, refusals, viewer connections and disconnections. | Audit |
| Command record | Three layers, described below. | Audit |
| Agent tool calls (agent variant) | Managed hooks record the agents' tool calls. For Claude Code and Codex a call is blocked when its record cannot be written. Two gaps are listed under [the agent variant](#the-agent-variant): Codex does not pass `write_stdin` to hooks, and OpenCode's record can be switched off by the user. | Audit. The block is Enforced for the shipped Claude Code and Codex. |
| Notice | A dialog at session start, the terminal banner (`/etc/motd`), and `oubliette-check`, which prints the policy in force from Xvnc's real arguments. | Notice |

Every **Enforced** row has a check in [test-oubliette.sh](test-oubliette.sh), named below by section. No root: `static`. Fixed environment, for variables and for arguments: `hostile`. Identity required, with exit code 64: `refusal`. Clipboard off and no transfer through the viewer: `running` (Xvnc's arguments read from `/proc`, the `Downloads` path) and `tamper` (an attempt to switch the clipboard back on from inside the session). One viewer: `running` checks that Xvnc runs with `-NeverShared 1 -DisconnectClients 1`; the test does not open two viewers. Session length: `tamper` (a shortened limit ends the session) and `hostile` (a longer one is ignored). Fail-secure: `tamper`, one container for each cause. PID 1 looks every 3 seconds, so the session ends within about 3 s of Xvnc or the forwarder exiting or being stopped, and 30 to 33 s after the heartbeat stops (33 s in the test).

## The monitoring record

### Format

Every record is one line on the container's standard output, which is the analysis log:

```
MESA_AUDIT v1 {"t":1797096085,"src":"init","ev":"session_start","user":"<cyverse-user>","exec_id":"<execution-id>","variant":"agent","version":"1.0.0-3-agent","base":"harbor.cyverse.org/vice/mesa-kasm@sha256:df13...","restart":"false","max_session_s":"28800","policy":"clipboard=off primary=off client_override=off watermark=user+execution_id dlp_log=info idle_disconnect_s=900 viewers=1"}
MESA_AUDIT v1 {"t":1797096513.566,"seq":5,"user":"<cyverse-user>","exec_id":"<execution-id>","src":"bash","ev":"cmd","pid":1190,"cmd":"bash -c ls -la /data-store","ppid":1163,"kind":"exec"}
MESA_AUDIT v1 {"t":1797096129.974,"seq":75,"user":"<cyverse-user>","exec_id":"<execution-id>","src":"claude","ev":"tool","phase":"denied","tool":"WebFetch","id":"toolu_...","cmd":"https://example.invalid/"}
MESA_AUDIT v1 {"t":1797096519,"src":"init","ev":"session_stop","user":"<cyverse-user>","exec_id":"<execution-id>","reason":"audit_forwarder_stopped","uptime_s":"23"}
```

These are lines from a test run with the identity replaced.

It uses the same channel and style as the metrics beacon's `MESA_METRICS v1 {...}` lines, and the Portal's Usage parser ignores it. Lines are at most 3900 bytes, so one line is one write and cannot be split by a beacon line. A record that would be longer has its text fields shortened and carries `"cut":true`; it stays valid JSON. The same lines are appended to `~/data-store/.oubliette/audit.log` on the working-directory volume. That copy survives a container restart, and Save & Exit uploads it with the rest of the working directory.

Common fields: `t` (epoch seconds), `user` (`IPLANT_USER`), `exec_id` (`IPLANT_EXECUTION_ID`), `src`, `ev`. Lines from the forwarder also carry `seq`, a counter that starts at 1 each time the forwarder starts. PID 1 writes its values as strings (`"uptime_s":"23"`).

`exec_id` is the job's execution (invocation) id, not the Analysis ID shown in the DE and the Portal. The DE maps one to the other: `GET /analyses/<analysis-id>/steps` returns it as `external_id`.

| `src` | `ev` | Written by | Other fields |
| --- | --- | --- | --- |
| `init` | `session_start` | PID 1 (`vnc_startup.sh`), directly | `variant`, `version` (the image tag), `base` (the base image digest), `restart` (`true` when the audit copy already existed: the container was restarted), `max_session_s`, `policy` |
| `init` | `session_stop` | PID 1 | `reason`, `uptime_s` |
| `init` | `refusal` | PID 1 | `reason` (`bad_user`, `bad_execution_id`), `detail`. The offending value is never printed, only its length; `user` or `exec_id` is empty when that value was the one refused. |
| `init` | `desktop_restart` | PID 1 | `count` |
| `init` | `tamper` | PID 1 | `detail` (`audit copy blocks on open`), once, when PID 1 gave up appending to the working-directory copy |
| `exec` | `cmd`, `cmd_repeat` | snoopy | `pid`, `ppid`, `exe` (the file name handed to exec), `cwd`, `tty` when there is one, `cmd`; `n` on a repeat |
| `bash` | `cmd` | bash layer | `pid`, `ppid`, `kind` (`exec` for `bash -c` and scripts, `line` for a line typed at a prompt), `cmd` |
| `proc` | `cmd` | `/proc` sweep | `pid`, `ppid`, `exe`, `cmd` |
| `xvnc` | `viewer_connected`, `viewer_disconnected` | Xvnc log | `peer`, `reason` (for example the idle timeout, or a new connection taking over) |
| `xvnc` | `http` | Xvnc log | `method`, `path`, `status`, for requests to `/api/` and for 4xx answers |
| `xvnc` | `clipboard_refused` | Xvnc log | `detail`: Xvnc refused a paste into the session |
| `xvnc` | `policy_violation` | Xvnc log | `direction`, `n`, `unit`: a clipboard transfer went through although the policy disables it; the session ends |
| `xvnc` | `dlp` | Xvnc log | `detail`: any other line of KasmVNC's DLP log, up to 300 characters |
| `claude`, `codex`, `opencode` | `tool` | agent hooks | `phase` (`pre`, `post`, `fail`, `denied`), `tool`, `id`, `path`, `cmd`, `status` |
| `audit` | `forwarder_start`, `startup_summary`, `session_state`, `suppressed`, `spill`, `beacon_gone`, `tamper`, `bad_event`, `forwarder_error` | forwarder | see below |

`session_stop` reasons: `signal` (the analysis was stopped), `max_session`, `xvnc_exited`, `audit_forwarder_exited`, `audit_forwarder_stopped`, `audit_forwarder_stalled`, `policy_violation`, `window_manager_loop`, and the startup failures `no_audit_spool`, `no_certificate`, `no_password_file`, `xvnc_start_failed`, `xvnc_log_missing`.

### Sources

PID 1 prints its own lines. Everything else goes through one long-lived forwarder, `/opt/oubliette/bin/oubliette-audit` (`/usr/bin/python3 -I`), which follows three files in the spool `/var/log/oubliette/` (owned by UID 1000, mode 0700) and the Xvnc log.

| Layer | File | What it sees |
| --- | --- | --- |
| snoopy (the Ubuntu 24.04 package), loaded through `/etc/ld.so.preload`, `only_uid:1000` | `exec.log` | Programs started through libc `execve()` and `execv()` by dynamically linked programs. |
| bash layer: `BASH_ENV=/etc/oubliette/bash-audit.sh`; the same file sourced from the top of `/etc/bash.bashrc`, for the non-interactive bash that skips `BASH_ENV` (standard input is a socket, which is how Node starts a child); and a prompt hook at the end of `/etc/bash.bashrc` | `bash.log` | The command string of every `bash -c` and bash script, and every line typed at an interactive bash prompt. This is how commands launched by Node, Go and Rust programs (the agents) are recorded, which snoopy does not see. |
| `/proc` sweep, every 5 s | none | Any process not already reported by the two layers above. A fork that still has its parent's command line is skipped. |
| Agent hooks (agent variant) | `events.log` | One record per hooked tool call, before and after it runs. |
| Xvnc log | `~/.vnc/*:1.log` | Viewer connections, `/api/` requests, 4xx answers, and the clipboard tripwire. |

The forwarder keeps the volume down so that the Portal's Usage charts and Logs tab keep working:

- Commands run in the first 15 seconds (the desktop starting) are counted in `startup_summary`, not listed.
- The beacon's own commands are dropped. The beacon runs in its own session, and records with that session id are skipped for as long as the beacon PID 1 started is still that same process (PID and start time). When it is gone the forwarder emits `beacon_gone` and skips nothing, so a later session that happens to get the same id is recorded like any other.
- The same command line and program, run again from the same directory within 2 seconds, becomes one `cmd_repeat` with a count. A `cmd_repeat` carries only `cmd` and `n`; the first record has the rest.
- Command records on the container log are rate-limited to a burst of 300, refilled at one every 2 seconds. A record over the limit is never dropped. It is written in full, marked `"limited":true`, to the working-directory copy only. When the copy cannot take it (it is not writable, or about 200 MB of such records are in it since the forwarder started) the record goes to the container log after all, so in those two cases the log gets noisy and the kubelet may rotate older lines away sooner. The forwarder then emits `suppressed` with the number of records (`n`), where they went (`in_copy`, `on_log`; `unrecorded` counts a record that could be written to neither and should always be 0), the number of different programs (`distinct`) and the eight most frequent (`top`). On the container log, records kept only in the copy show as a gap in `seq`.
- Rate-limited records are committed on the container log before they are written. The forwarder holds them for a moment (at most 256 records, and never across its half-second pause), emits `spill` with `n`, the number of rate-limited records since the forwarder started, and `sha256`, the digest over exactly those lines in order, and only then writes the records. The session user can edit the copy but cannot take a line off the container log, so a rate-limited record that is removed from the copy or changed in it no longer matches, and that includes the last ones written before the forwarder was killed. [verify-audit.py](verify-audit.py) `--log <container log> --copy <audit.log>` collects the rate-limited records of each forwarder run from the copy and the log and checks three things: every checkpoint's digest; that none is missing after the last checkpoint and none exists that no checkpoint covers; and that the run's sequence numbers have no hole over log and copy together. It exits 0 when they agree and 1 when they do not or when the log it was given cannot settle it (checkpoints rotated away, for example, or a line so stuffed with audit markers that a record could hide in it). Run it on the log and the copy of an analysis that has ended. This makes tampering with the copy detectable. It does not prevent it, it does not bring the removed text back, and anyone in the session can cause a mismatch on purpose.
- `session_state` (uptime and counters) is emitted every 10 minutes, so any surviving window of the log carries the user and execution id.
- `tamper` is emitted when a spool file is removed, replaced or truncated, and when the working-directory copy is (checked twice a second; the forwarder then starts a new copy). An edit that keeps the same file and size is not seen at the time; the checkpoints show it afterwards. A copy path that is not a plain file (a FIFO, a link, a directory, or a path under something that is not a directory) is reported as `audit copy is not a regular file`; neither the forwarder nor PID 1 waits on it, and rate-limited records go to the container log until it is a file again. The forwarder's heartbeat reaches PID 1 through a pipe that PID 1 opened before the desktop started, not through a file: while it watches, PID 1 waits on nothing the session user can replace or hold. It appends its own events to the copy through a helper that gets two seconds, and otherwise reads only `/proc`.

In the test run an idle desktop added no audit line in 60 seconds, and the beacon's `MESA_METRICS` lines kept appearing.

### What is not captured

- File contents, program output, keystrokes, clipboard contents and the screen. KasmVNC's DLP log stays at `info`; `verbose` would log keystrokes and clipboard contents and is never used.
- **A blocked copy out of the session.** KasmVNC 1.3.4 logs nothing when the session's clipboard is withheld from the viewer. The other direction is logged: a paste into the session that Xvnc refuses appears as `clipboard_refused` (seen in a browser test as `DLP: refused to receive binary clipboard, too large`). A transfer that completes (`DLP: client ...: sent|received N ... clipboard bytes`) is the tripwire: it is reported as `policy_violation` and ends the session.
- What a program does after it starts: Python, R or Node code, network connections, files read and written. For a Data Store transfer the `gocmd` command line is recorded, not what was transferred.
- Short-lived programs started by something other than libc `execve`/`execv` or bash: `posix_spawn`, `execvp`, static binaries, and the Go, Rust and Node runtimes. They are seen only if they are still running at the next sweep. In the test a Node child that ran `bash -c` was recorded by the bash layer, and a Node child program that lived 15 s by the sweep; a Node child that exits at once is not recorded.
- Input sent to a program that is already running: what is typed into a Python, R or SQL prompt, and what Codex sends with its `write_stdin` tool.
- Shell commands that are only builtins in a shell other than bash (for example `sh -c` with dash).
- The last moment before the forwarder is killed. A command reaches the forwarder up to half a second after it ran, and a rate-limited record is held in memory for an instant before it is committed. Killing the forwarder ends the session and shows on the log as `session_stop` with `audit_forwarder_exited`; what it had not read or committed by then is not recorded.
- Prompts sent to the local model and its answers.
- Anything the session user hides on purpose (point 3).

### Logs contain PHI

Command lines, working directories, file paths and agent command strings are recorded as typed, cut at 1500 characters (1000 for agent tool calls); no flag marks the cut, so a `cmd` of exactly that length was probably longer. They can contain PHI: a patient identifier in a file name, a search pattern, a SQL query. The record goes to three places a platform operator does not control: the analysis log (readable by the analysis owner), the `logs` folder VICE saves to the owner's Data Store, and the copy in the working directory that Save & Exit uploads. Treat all three as PHI. Where they may be stored, who reads them and for how long they are kept are institutional decisions listed in [PLATFORM.md](PLATFORM.md).

## The agent variant

The agent image is the user image on the GPU base, plus three agent CLIs that can talk to one local model and to nothing else.

**Local model only.** Ollama (from the GPU base) listens on `127.0.0.1:11434`. One model, `qwen3.5:9b` by default (`make build-agent model=...`), is pulled at build time by [ollama/bake-model.sh](ollama/bake-model.sh), checked against `model_digest`, and stored in root-owned `/opt/ollama/models`. The image sets `OLLAMA_MODELS`, `OLLAMA_NOPRUNE=1` and `OLLAMA_NO_CLOUD=1`. The last one matters: without it a loopback Ollama forwards requests for `:cloud` models to ollama.com. `ollama pull` fails on the baked store because the session user cannot write it.

The build pins `qwen3.5:9b` at digest `56671c2ab9385f9cfcb404638e32cd62d88e3501d44822208363c010179a3c90` (`model_digest` in the Makefile; the build stops when the registry serves anything else). Ollama serves it with a 65536-token context (`context_length`). At that size the model ran fully on one 16 GB Tesla T4 (7.6 GB of GPU memory, driver 535.216.03), which is the GPU the live prompts were tested on. The first prompt in a new container waits about 90 seconds for the model to load; every VICE session starts that way.

These are defaults, not containment. The session user can start a second `ollama serve` without `OLLAMA_NO_CLOUD`, or with a model store of their own.

**What was removed** from the GPU base, beyond what both variants lose. By [remove-apps.sh](remove-apps.sh): Antigravity (`agy`), Claude Code Router (`ccr`), `aiverde-setup`, `ollama-setup`, and `~/.gemini`, `~/.claude-code-router` and `~/.config/aiverde`. By [agents/install-agents.sh](agents/install-agents.sh): the agent configuration the base keeps in the home directory, and with it every hosted MCP server entry; `irods-mcp-server`; and the MESA MCP server `mesa-mcp`. The base's `mesa-ollama-start`, `mesa-gpu-check` and GPU banner use `curl`, which is gone, so the image ships its own versions of the three ([ollama/](ollama)).

**Where the agents live.** The base installs Claude Code, Codex, OpenCode and the filesystem MCP server in the home directory, which the user can write. A root-owned policy that launches a user-writable program enforces nothing, so the image moves them to the root-owned prefix `/opt/oubliette/agents`, with launchers in `/usr/local/bin` (`claude`, `codex`, `opencode`, `mcp-server-filesystem`), and leaves nothing of them in the home. `/home/kasm-user/.local/bin` and `~/.npm-global/bin` are not on the session `PATH`. The versions are the ones the pinned base carries, and the build stops if they differ: Claude Code 2.1.310, Codex 0.164.0, OpenCode 1.19.4, filesystem MCP server 2.0.1.

**MCP.** One server is configured: `filesystem`, rooted at `/home/kasm-user/workspace`, not at `~/data-store`, which is the volume Save & Exit uploads. The MESA MCP server of the GPU base is not kept. One of its tools queries an ontology service on the web (`www.ebi.ac.uk`), it offers Data Store ticket and permission tools, and it has no switch to turn those off. The Data Store is reached through the `/data-store` mount and `gocmd`.

**Managed settings and their limits.** Each agent reads a root-owned system configuration. For Claude Code and Codex it held against the session user in the shipped binary: hostile user settings, project settings, environment variables and command-line flags did not change the endpoint, the model, the hooks or the MCP servers in the tests, apart from the limits in the table. OpenCode has no layer a user cannot override.

| Agent | Root-owned files | What they fix | Known limits |
| --- | --- | --- | --- |
| Claude Code | `/etc/claude-code/managed-settings.json`, `managed-mcp.json`, `CLAUDE.md` | Custom-endpoint provider only, with `ANTHROPIC_BASE_URL=http://127.0.0.1:11434`; every model alias mapped to the baked model; WebFetch and WebSearch denied; telemetry, feature flags, error reporting, surveys and updates off; managed hooks, managed permission rules and managed MCP servers only; a minimum client version. | A different or older client does not read these keys. Managed hooks also ran in `--bare` mode. |
| Codex | `/etc/codex/requirements.toml`, `managed_config.toml` | A custom provider at the loopback endpoint as the only provider (`oss_provider` alone would leave plain `codex` pointed at OpenAI); web search off; analytics off; managed hooks only; the `filesystem` MCP server pinned by command line. The launcher refuses `--oss`, `--local-provider` and `--remote`. | **It runs the commands the model chooses without asking and without a sandbox** (`danger-full-access`, approval `never`): Codex's own sandbox cannot start in an unprivileged container, and this version has no per-command approval mode to fall back on. `write_stdin`, the tool that sends input to a program started earlier, is not passed to hooks, so what the model types into a running shell or interpreter is not recorded. Started by its path under `/opt/oubliette/agents`, `--oss` probes an address the user names and `--remote` connects to one; the conversation itself still goes to the pinned provider. A different client does not read these files. |
| OpenCode 1.19.4 | `/etc/opencode/opencode.json` | `enabled_providers: ["ollama"]`, sharing and auto-update off, web tools denied, the audit plugin, managed instructions. The launcher ignores project configuration (`OPENCODE_DISABLE_PROJECT_CONFIG=1`), refuses `--pure` and unsets the variables that replace the managed configuration. | **None of it is enforced against the session user.** The user's own `~/.config/opencode/opencode.json` can allow the web tools again for an agent and add MCP servers, one kind of which is a local command that starts at once and leaves no tool-call record. Started by its path, `--pure` skips the audit plugin and `OPENCODE_TEST_MANAGED_CONFIG_DIR` switches the managed directory off. Its tool-call record is best effort; the bash layer still records the command strings it runs. |

The managed files fix the configuration of the agents as shipped. They do not stop the session user from running a modified or different client. Only egress control on the platform does.

**Tool-call record.** The hook ([agents/audit-hook.py](agents/audit-hook.py)) writes the tool name, tool-use id, file path, the command or query (at most 1000 characters, on one line) and the exit status. It never writes file contents, edit strings, patches, prompts or tool output. For Claude Code and Codex the `pre` hook exits 2 when the record cannot be written, which blocks the tool call. A hook that hangs blocks as well: Claude Code through `onFailure: block`, Codex because the hook is killed after 10 seconds, inside the 15 seconds after which Codex would go ahead without it.

**Instructions.** The agents are told, in managed locations, that PHI is present, that the network is not to be used, that nothing is to be exported and that their commands and tool calls are logged ([agents/OUBLIETTE-AGENTS.md](agents/OUBLIETTE-AGENTS.md)). Instructions are advice to a model, not a control.

## Build, test, push

The [Makefile](Makefile) is the only build entry point. It pins the base images by digest and passes [`../sandbox`](../sandbox) as the named build context `sandbox`, which carries the unmodified lockdown script. A plain `docker build .` fails, because BuildKit then looks for an image called `sandbox`.

```bash
cd kasm/oubliette
docker login harbor.cyverse.org
make pull-base                     # the two pinned base images

make build test                    # user image; no GPU needed
make push                          # refuses if the tag is already on Harbor

make build-agent                   # agent image; pulls the model (network, about 7 GB)
GPU=0 make test-agent              # GPU=<index> picks the device for the live prompts
make push-agent
```

`make print-tag` and `make print-tag-agent` print the two image references; `make print-base` and `make print-max-session` print the pinned user base and the session limit. CI reads all four. `make run` and `make run-agent` start the image on `127.0.0.1:6901` with `IPLANT_USER=$USER`. Outside VICE the desktop has no authentication, so the port is bound to loopback; on a remote host, tunnel to it (`ssh -L 6901:127.0.0.1:6901 <host>`). Without `IPLANT_USER` the container refuses to start.

The build needs the network (hashed wheels from PyPI, `snoopy` from apt, the Ollama model). The agent build host needs room for the GPU base and the agent image on top of it, and an NVIDIA GPU with nvidia-container-toolkit for the live prompts in `test-agent`. The version, tag and session-limit build arguments are declared after the download steps in the Dockerfile, so a new `image_rev` reuses the cached venv, snoopy and model layers.

[test-oubliette.sh](test-oubliette.sh) `IMAGE [user|agent]` starts the image as VICE does (UID 1000, `IPLANT_USER`, plain HTTP on 6901) and checks:

- **static** (no desktop, as UID 1000, no network): the sandbox assertions; every removed program is absent; policy files are root-owned and not writable; the audit spool and the home belong to UID 1000; snoopy and the bash layer each record a command; the forwarder, run by hand on scratch spools, leaves out the beacon's commands only while the beacon is that same process, never drops a rate-limited record (copy full, under a path that is not a directory, a FIFO, or capped), and, killed in the middle of a burst of 200,000 commands, leaves no rate-limited record in the copy that a checkpoint on its output does not cover; npm, pip, conda, Go and git are offline; `cyverse-login`'s Python, `gocmd` and the analysis Python work; `/etc/motd` names nothing that was removed; no shipped script calls `curl` or `wget`.
- **refusal:** a missing or malformed `IPLANT_USER` or `IPLANT_EXECUTION_ID` (nine cases) exits with code 64 and leaves a `refusal` line that does not repeat the rejected value.
- **running:** `GET /` answers over plain HTTP; a file in `~/Downloads` is not served; the only listeners are 6901 and, on the agent image, loopback 11434; Xvnc's arguments carry the policy; `session_start` and the metrics beacon both appear; nothing runs as root; `oubliette-check` agrees. A second desktop with `--network none` answers without a STUN lookup. `docker stop` leaves `session_stop` on the log and in the copy, and no tamper line. A container restarted in place twice keeps its beacon, and its three forwarder runs verify against the copy.
- **hostile:** started with `VNC_RESOLUTION='1280x720 -AcceptCutText 1'`, `KASM_VNC_PATH`, `LD_PRELOAD`, `VNCOPTIONS`, `BASH_ENV`, `PATH`, `OLLAMA_*` and similar, with a permissive `~/.vnc/kasmvnc.yaml` planted, with `OUBLIETTE_MAX_SESSION=999999` and with a command after the image name: Xvnc's arguments are those of a clean start, none of the values reach the desktop, the session limit is the baked one and the command does not run.
- **audit:** a marker run in a desktop terminal, typed at a prompt, by `bash -c`, by `/bin/sh -c`, by a Python subprocess and by Node children each reaches an audit line; so do a program at a 3800-character path and one in a directory with a long non-ASCII name; every audit line is one JSON object; the same command run from three directories gives three records; crafted lines written to the spool do not stall the forwarder. In a desktop of its own, a burst of 400 commands past the rate limit is recorded in full, the over-limit ones in the working-directory copy; `verify-audit.py` accepts that copy against the container log and rejects it with one such record deleted, with one edited, with all of them removed, with its tail cut off, with a line of 100,000 audit markers added, and against a log without the checkpoints.
- **idle:** an untouched desktop adds no audit lines for a minute.
- **tamper** (one container each): a permissive `~/.vnc/kasmvnc.yaml` plus killing Xvnc ends the container without a permissive restart; killing the forwarder, stopping it, and keeping its heartbeat from arriving each end it; a FIFO in place of the audit copy, or a lease held on a file in PID 1's way, does not keep the session alive once the forwarder is killed; writing to PID 1's timer pipe does not make it report a blocked copy; removing, replacing or truncating the audit copy is reported and the session goes on; a clipboard-transfer line in the Xvnc log ends it, a refused-paste line is reported and does not; switching the clipboard on from inside the session changes nothing; killing the metrics beacon is reported (`beacon_gone`) and the session goes on; killing the window manager restarts the desktop only; the session ends at a shortened `OUBLIETTE_MAX_SESSION`.
- **agent** (no GPU needed): launchers and managed configuration are root-owned and point at loopback only; the hook blocks when it cannot write and is bounded in time; the Codex launcher refuses `--oss`, `--local-provider` and `--remote`; OpenCode ignores a project's `opencode.json`; canned tool events piped into the hook produce audit lines with no content; Ollama lists the baked model with cloud disabled, refuses a pull and refuses `:cloud` models; each agent, given a prompt, fails on the loopback endpoint and nowhere else (Codex's error names no endpoint, so its check is reported as SKIP).
- **gpu** (agent, `GPU=<index>`): one prompt per agent against the local model produces a tool-call audit event. It is retried three times and reported as SKIP, not FAIL, when the model never emits a tool call.

The exit status is the number of failed checks. Not covered by the test: two viewers at once, the watermark as drawn (checked by eye in a headless browser on both images), and anything that needs VICE or the DE.

**Recorded run** (2026-12-13, on the GPU build host: three Tesla T4, driver 535.216.03, Docker; images built by `make build` and `make build-agent` from this tree):

| Image | Checks | Passed | Failed | Skipped | Time |
| --- | --- | --- | --- | --- | --- |
| `1.0.0-3` (user) | 75 | 75 | 0 | 0 | 8 min 21 s |
| `1.0.0-3-agent`, `GPU=2` | 101 | 100 | 0 | 1 | 13 min 30 s |

The skip is the Codex endpoint check described above. All three agents produced a tool-call audit event on the first prompt against `qwen3.5:9b`. Revisions 1 and 2 passed the suite as it stood then (62 and 88 checks, then 66 and 92) and fail checks added since: revision 2 fails the checks for a FIFO in place of the audit copy, for a lease on the heartbeat file, for a heartbeat that stops arriving, and for changes to the audit copy. Neither image has been run on VICE.

**CI.** [harbor-oubliette.yml](../.github/workflows/harbor-oubliette.yml) is manual (Actions → harbor-oubliette → Run workflow) and builds the **user variant only**. It takes the tag, the base digest and the session limit from the Makefile, so a CI build and `make build` produce the same image, and prints a warning when `mesa-kasm:latest` has moved past the pinned digest. It stops if the tag is already on Harbor or if `de/tool-user.json` does not name that tag, builds with the runner's default Docker driver, runs `test-oubliette.sh` on the built image and pushes only when it passes. Run with the `push` input off, it builds and tests only, without logging in to Harbor, and does not refuse a tag that is already there. The Harbor login happens after the test, directly before the push, and the third-party actions are pinned by commit. It has not been run on GitHub yet. The agent image is the GPU base plus the model and needs a GPU to test, so it is built, tested and pushed from the GPU build host, as `:gpu` and `grime_ai` are. [security.yml](../.github/workflows/security.yml) lints `oubliette/Dockerfile` with hadolint on pull requests and scans both published Oubliette tags with trivy weekly. The scan reads the tags from `make print-tag` and `print-tag-agent`, so it follows `image_rev`. Both workflows need the `HARBOR_USERNAME` and `HARBOR_PASSWORD` repository secrets.

## Image revisions

The tag is `<version>-<image_rev>`, with `-agent` appended for the agent image. `1.0.0-1` is the first build of version 1.0.0. Revisions 1 and 2 were pushed and superseded before any DE tool named them; their tags were removed from Harbor on 2026-12-13. In revision 1 the forwarder itself left commands out of the record in two cases, a burst past the rate limit and a session that inherited the metrics beacon's exemption; revision 2 records both. Revision 2 had two more gaps. The records of such a burst existed only in the working-directory copy, where a line could be removed without a trace: revision 3 commits to them on the container log first, which makes that detectable, and reports a copy that is removed, replaced or cut short. And in revisions 1 and 2 a FIFO put in the place of the copy or of the forwarder's heartbeat file stalled PID 1, after which the session outlived a killed forwarder: in revision 3 the heartbeat is a pipe, and neither PID 1 nor the forwarder waits on a file the session user can replace. Use revision 3.

- **Bump `image_rev` in the Makefile for every rebuild that is pushed**, whatever the reason: a new base digest, a changed script, a new model digest.
- **Never overwrite a pushed tag.** A DE tool names a tag, and VICE pulls the image at every launch, so a tag that moves changes the app without anyone editing it. `make push`, `make push-agent` and the CI workflow refuse when the tag is already on Harbor, and also when the lookup fails for any reason other than "not found". Nothing on Harbor refuses yet; a tag-immutability rule is requested in [PLATFORM.md](PLATFORM.md).
- **The base is pinned by digest** (`base_user` and `base_agent` in the Makefile), so a tag identifies the base it was built on. The digest is also recorded in the image label `org.cyverse.mesa.oubliette.base`, in `/etc/oubliette/release` and in every `session_start` line.

To rebuild on new base images:

1. `make base-digests` prints the current digests of `mesa-kasm:latest` and `:gpu`. Put them in `base_user` and `base_agent`.
2. Bump `image_rev`.
3. Set `version` and `container.image.tag` to the new tag in [de/tool-user.json](de/tool-user.json) and [de/tool-agent.json](de/tool-agent.json).
4. Build, test and push both images.
5. Run `de/register.py` again (below). It creates a new tool version and a new app version labelled with the tag. The earlier tool versions and tags stay as they were.

The published images are frozen while their base images are rebuilt weekly, so the weekly trivy scan of a frozen tag will list fixes the base already has. Rebuild on a schedule the data owner agrees to.

To move to a new Oubliette version, change `version` in the Makefile and set `image_rev` back to 1.

## DE tools and apps

| | User | Agent |
| --- | --- | --- |
| DE app | **KASM Ubuntu Oubliette** | **KASM Ubuntu Oubliette (Agent)** |
| Tool (name / version) | `mesa-kasm-oubliette` / `1.0.0-3` | `mesa-kasm-oubliette-agent` / `1.0.0-3-agent` |
| Spec | [de/tool-user.json](de/tool-user.json) | [de/tool-agent.json](de/tool-agent.json) |
| Image tag | `1.0.0-3` | `1.0.0-3-agent` |
| Resources | up to 8 cores, 4–16 GiB | 4–8 cores, 16–32 GiB, 1 × NVIDIA A16, 2 GiB `/dev/shm` |
| Created through | `POST /tools` (any account): the tool is **private** | `POST /admin/tools` (DE admin): the tool is **public at once** |
| Time limit | 8 h (`time_limit_seconds: 28800`) | 8 h |

Both: interactive, `bridge` network, cas-proxy, port 6901, UID 1000, working directory `/home/kasm-user/data-store`, skip `/tmp` mount, no entrypoint override, no app parameters.

Notes on the specs:

- **The tool version is the full image tag.** One image tag is one tool version, and a tool is never edited in place.
- **The time limit is only the ceiling offered at launch.** The owner can press Extend afterwards. The 8-hour maximum is enforced in the image.
- **The user tool has no admin-only field**, so it can be created without a DE admin account and stays private. That costs two things. Memory is capped at 16 GiB, and the tool is `restricted`, which is what the non-admin API stores for every tool. And it has no `/dev/shm` device, so the desktop runs with Kubernetes' default 64 MiB of shared memory; the MESA Portal's DE Tools page shows a warning for that (T16). Adding the device makes the tool an admin tool, which is public.
- **The agent tool needs the admin API** for the GPU request, the `/dev/shm` device and 32 GiB of memory.
- `pids_limit` is not set: Kubernetes VICE stores it and does not apply it.
- "(Agent)" is on purpose not the "(GPU)" suffix that the MESA Portal's `link_app_variants` pairs, so the two apps stay separate cards.

The test suite runs the user desktop with 64 MiB of shared memory (`--shm-size 64m`) and passes with it. Heavy graphical programs were not tried at that size.

### Registration

[de/register.py](de/register.py) creates the tools and the private apps through the Terrain API. It reads credentials only from the environment, and `--dry-run` signs in and reads but writes nothing.

```bash
export VICE_INTEGRATOR_USERNAME=<cyverse-user>
read -rs VICE_INTEGRATOR_PASSWORD && export VICE_INTEGRATOR_PASSWORD

python3 de/register.py --dry-run          # user tool + app: what would be created
python3 de/register.py                    # create them

export DE_IMPLEMENTOR_EMAIL=<contact address shown on the DE tool>
python3 de/register.py --agent-only --admin --dry-run
python3 de/register.py --agent-only --admin   # DE admin account
```

What it does:

- Reuses a tool with the same name and version, and an app with the same name that you own. Running it twice changes nothing.
- Always creates the user tool through `/tools`, also when `--admin` is given, so that it stays private.
- Refuses the agent variant without `--admin` before it signs in, and prints a warning before it creates the admin tool, because that tool is public as soon as it exists.
- Compares what Terrain stored with the JSON file, top-level keys and container keys. It stops before touching the app when the version, the time limit, the image name or tag, the UID, the port, the GPU request or the `/dev/shm` device differ, and prints other differences as warnings.
- When the app exists but has no version labelled with the tool version (a rebuild), it adds an app version on the new tool.

It was run only against a local stand-in for Terrain, never against the DE. Nothing is registered yet.

### Who gets access

- **The apps are private and stay private.** Access is granted by sharing the app with a CyVerse team in the DE (Apps → Share → the team). Do not publish them: publishing makes the app visible to every DE user and makes its private tool public.
- **The agent tool is public** from the moment it is created, because every tool created through the admin API is. Any DE user can build their own app on it, with their own environment variables and arguments. The image is also public on Harbor. Neither the tool nor the image is an access control: the only thing they give anyone is this locked-down desktop. Access to PHI is decided by Data Store permissions (point 1).
- Sharing the app is not sharing the data. Each team member still needs their own permission on the PHI collections.
- If the apps are added to the MESA Portal catalog, use the **Team only** visibility.

Not checked yet, because nothing is registered: that a team member can launch the shared user app although its tool is private.

## Differences from the swcacti prototype

The prototype is `swcacti/` in [cyverse-vice/kasm-ubuntu](https://github.com/cyverse-vice/kasm-ubuntu). It was never published.

- **Base.** The prototype built its own desktop from `kasmweb/ubuntu-noble-desktop`. Oubliette is a layer over the published MESA KASM images, pinned by digest, and reuses the sandbox lockdown and the metrics beacon.
- **Watermark.** The prototype's template used `${USER}`, which VICE does not set. Its startup script patched the username into a copy of the configuration in the user-writable `~/.vnc/kasmvnc.yaml`, and without `IPLANT_USER` it wrote `unknown` and started anyway. Oubliette puts `IPLANT_USER` and `IPLANT_EXECUTION_ID` in the root-owned template, validates both, and refuses to start without a user.
- **Egress.** The prototype's iptables rules never ran: the container is UID 1000 without `NET_ADMIN`. Oubliette makes no such attempt and lists egress control as a platform requirement.
- **Clipboard.** The prototype set `allow_override_standard_vnc_server_settings: false`. That drops `-AllowOverride`, and Xvnc's built-in default then lets any program in the session turn the clipboard back on. Oubliette passes `-AllowOverride AcceptPointerEvents`.
- **Configuration precedence.** The prototype wrote its policy to `~/.vnc/kasmvnc.yaml`, which the user can edit and which has the highest precedence. Oubliette's policy is root-owned and the user file is not read.
- **Downloads.** KasmVNC serves `~/Downloads` on the session URL. The prototype left that in place.
- **Removal.** The prototype's purge largely did nothing: one package name unknown to apt makes `apt-get purge` remove nothing, and `|| true` hid it. It also disabled tools with `chmod 000`. Oubliette removes each item by the method that fits it and fails the build when one is left.
- **Privilege.** The prototype purged `sudo` only. Oubliette also removes every setuid and setgid bit and file capability.
- **Monitoring.** The prototype had KasmVNC's DLP log only, which records nothing for a blocked clipboard attempt. Oubliette records session, viewer, command and agent tool-call events.
- **Session limit.** The prototype relied on KasmVNC's auto-shutdown and on a Kubernetes CronJob that VICE does not have. Oubliette enforces the limit in PID 1.
- **Failure handling.** The prototype's startup exited 0 on an error. Oubliette exits non-zero with a reason in `session_stop`, and restarts the window manager where the prototype would have ended the session.
- **Launch environment.** The prototype's `vncserver` line expanded launch-time variables unquoted. Oubliette replaces the environment before anything runs and uses literals.
- **Agents.** The prototype had no agent variant.
- **Platform notes.** The prototype's `K8s_config.md` assumed a namespace and pod specification of its own. [PLATFORM.md](PLATFORM.md) is written against how VICE builds pods.
- **Tests.** The prototype had none.

## Layout

```
Dockerfile                 one Dockerfile, two images (OUBLIETTE_VARIANT=user|agent); build through the Makefile
Makefile                   version, image_rev, base and model digests; build / test / push (+ -agent), run, print-*, base-digests
README.md  PLATFORM.md     this file; what CyVerse has to configure
oubliette-init.c           static entrypoint: replaces the launch environment
vnc_startup.sh             session startup, PID 1: identity check, Xvnc, desktop, forwarder, monitor loop
kasmvnc.yaml               -> /etc/kasmvnc/kasmvnc.yaml, the KasmVNC policy
oubliette-audit.py         audit forwarder -> MESA_AUDIT lines
verify-audit.py            for auditors: checks an audit copy against the container log (not in the image)
snoopy.ini  bash-audit.sh  bashrc-audit.sh     command-record layers
remove-apps.sh  offline/   software removal with verification; offline package-fetcher configs
.dockerignore              keeps the build context to what the Dockerfile reads
requirements.lock          hashed pins for /opt/oubliette/venv
oubliette-check.sh         prints the policy in force
motd-oubliette.sh          terminal banner (/etc/motd)
consent/  applications/    start-of-session notice; menu entry for oubliette-check
agents/  ollama/           agent variant: managed settings, hooks, install script; model baking and Ollama scripts
de/                        tool-user.json, tool-agent.json, register.py
test-oubliette.sh  tests/  IMAGE [user|agent]; probes, canned hook payloads and fixtures the test uses
```
