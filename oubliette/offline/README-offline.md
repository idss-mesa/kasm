# offline/ — package fetchers pointed nowhere

Notes for whoever maintains `oubliette/`. Not shipped in the image (the build
bind-mounts this directory; `remove-apps.sh` copies the files into place).

`remove-apps.sh <user|agent>` installs these after it has removed the apps, then
asks each tool, as uid 1000, what it now believes. The build fails if an answer
is wrong.

| File | Installed as | Read by | Checked in the build with |
|---|---|---|---|
| `pip.conf` | `/etc/pip.conf` | system pip, `/opt/mesa`, `/opt/oubliette/venv`, `/opt/conda` | `pip config list` shows `global.no-index='true'` |
| `npmrc` | `/usr/local/lib/node_modules/npm/npmrc` | npm, npx | `npm config get registry` is `http://127.0.0.1:9/`, with a `~/.npmrc` present |
| `condarc` | `/etc/conda/.condarc` (agent variant) | conda, mamba, micromamba | `conda config --show offline` is `True` |
| `go.env` | `/usr/local/go/go.env` | go | `go env GOPROXY` is `off`, `GOTOOLCHAIN` is `local` |
| `gemrc` | `/etc/gemrc` | gem | `gem sources` lists only `http://127.0.0.1:9/` |
| `gitconfig` | `/etc/gitconfig` | git | `protocol.git.allow` is `never`; `git ls-remote https://...` fails with "not a git command" |

## This is deterrence

It makes the plain command fail (`pip install x`, `npm i x`, `conda install x`,
`go get x`). It does not stop someone who wants a package. Python, Node, Perl
and bash can open sockets, and nothing in the image can block egress on VICE.
Each setting also has an override the session user controls:

- **pip**: `PIP_CONFIG_FILE=/dev/null`, `PIP_NO_INDEX=0`, `--index-url`, or a
  `pip.conf` in `~/.config/pip/` or inside a venv.
- **npm**: `--registry`, `npm_config_registry`, or `registry=` in `~/.npmrc` or a
  project `.npmrc`. The builtin level is the lowest of npm's four levels; it is
  used because it is the only one at a root-owned path in this image. `/etc/npmrc`
  is never read (Node is the nodejs.org tarball), and the "global" level follows
  the prefix, which the base sets to `~/.npm-global`.
- **conda**: the `#!final` marker held against `~/.condarc`, `/opt/conda/.condarc`,
  `CONDARC=` and `CONDA_OFFLINE=false` (conda 26.7.2). It does not hold for
  **mamba and micromamba** 2.9.0: `~/.mambarc`, `MAMBA_OFFLINE=false` and
  `--no-rc` all turn offline mode off. `/opt/conda` is owned by the session
  user, so conda itself can be edited too.
- **go**: `go env -w GOPROXY=...` (writes `~/.config/go/env`) or the environment.
- **gem**: `~/.gemrc` or `--source`.
- **git**: `-c protocol.git.allow=always`, `~/.gitconfig` or `GIT_ALLOW_PROTOCOL`
  bring `git://` back. They do not bring back `https://`: the helper binaries are
  deleted (`git: 'remote-https' is not a git command`). The file denies only
  `git://` on purpose, so that an https attempt fails with that message, which
  `test-oubliette.sh` looks for; a blanket `protocol.allow = never` changes it to
  "transport 'https' not allowed".

Not configured, because there is no root-owned place that works:

- **corepack** (yarn/pnpm downloader) ignores npmrc; it is deleted instead.
- **cpan** keeps its configuration in `~/.cpan`.
- **apt** needs root to install. `apt-get download curl` as uid 1000 fails
  ("Can't find a source"): `/var/lib/apt/lists` is empty and root-owned.
- **R** is not in either base image. `remove-apps.sh` fails the build if it
  ever appears, so that an `Rprofile.site` gets added.

## Order in the Dockerfile

After everything that downloads (the analysis venv, snoopy, the model, the
agents) and before `mesa-sandbox-lockdown.sh`. `/etc/pip.conf` breaks any later
`pip install` from an index; the npmrc breaks any later `npm install`.

## Choices

- **Go**: `GOPROXY=off`, `GOSUMDB=off`, `GOVCS=*:off`, `GOTOOLCHAIN=local`.
  No `GOFLAGS`: `-mod=mod` would make `go build` try to resolve missing modules
  (and fail more often), `-mod=vendor` would break builds that use the module
  cache.
- **npm**: `offline=true` as well as the loopback registry, so `npm install`
  fails at once with `ENOTCACHED` instead of retrying a refused connection for
  about a minute. Port 9 is the discard port; nothing listens on it.
- **Ownership**: the Node tarball's files belong to uid 1001 (`kasm-recorder`
  in the Kasm base). `remove-apps.sh` gives root the directories under
  `/usr/local` and the npm package, so the npmrc sits in a root-owned chain. The
  node binary and headers keep uid 1001: changing them would copy about 190 MB
  into the layer, and no process runs as 1001.
