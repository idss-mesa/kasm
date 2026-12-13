# KASM Ubuntu Oubliette — what the platform has to do

The Oubliette images deter, attribute and record. They do not contain data. This file lists what CyVerse would have to configure before a session in one of them is an enclave for protected data, and the questions that only the institution can answer. It replaces `K8s_config.md` of the `swcacti` prototype.

That earlier file described a namespace and a pod specification of its own (pod security context, PVCs, RBAC, a reaper CronJob). On VICE nobody who registers a tool controls any of that: the pod is built by the DE from the tool record. So every item below is a request to CyVerse, with the reason, what the image does in the meantime, and a check that shows whether the item is in place.

Nothing here has been agreed with CyVerse or tested on VICE. Using these images, with or without the items below, is not by itself HIPAA compliance.

## How VICE runs these images

The requests follow from these behaviours. Each is marked with where it comes from: **source** means read in the DE's app-exposer or apps service source in December 2026; **guide** means the MESA Portal's [DE Tools & Applications guide](https://github.com/idss-mesa/mesa-portal/blob/main/docs/ADMIN_DE_TOOLS_APPS_GUIDE.md); **review** means the MESA VICE security review of 2026-10-26, which read app-exposer, vice-proxy and vice-operator; **design review** means the review of the Oubliette plan in December 2026, which read the DE source for the points marked so. None was observed on the production cluster for this work.

| Behaviour | Consequence here | From |
| --- | --- | --- |
| An analysis is a one-replica Deployment with `restartPolicy: Always`. | **An exit is a reset, not an end.** When the container exits, the kubelet starts it again in the same pod and analysis: fresh home directory, same working-directory volume. The image's 8-hour limit and its fail-secure exits reset the session; they do not end the analysis. | source |
| Kubernetes keeps the log of the current container instance and one previous instance. | Two exits in a row drop the oldest part of the audit trail from the container log. Whether the DE's log view and the saved `logs` folder include earlier instances was not checked. | Kubernetes default; the DE side was not checked |
| The container runs as the tool's UID (1000) and group. The analysis container gets no capability drop, no `allowPrivilegeEscalation: false` and no read-only root filesystem. No service-account token is mounted. | The image removes every setuid and setgid file and file capability itself, so there is nothing to escalate with. | source (UID), review (the rest) |
| The DE injects `REDIRECT_URL`, `IPLANT_USER` (the submitter) and `IPLANT_EXECUTION_ID` (the invocation id). A DE app can add its own environment variables and arguments, and they reach the container. | The image replaces the launch environment with a fixed one and drops arguments. The watermark and audit record name the **submitter**: a person the analysis is shared with works under the owner's name. | source |
| The first container port is proxied by vice-proxy, which signs the user in with CyVerse Keycloak and admits the owner and the users the analysis is shared with. Readiness is a plain-HTTP `GET /` on that port at the pod address. | KasmVNC has to serve plain HTTP on `0.0.0.0:6901` with its own login off. Everything that keeps other pods and other users out is vice-proxy and the cluster's NetworkPolicies, not the image. | guide |
| The user's Data Store is mounted read-write at `/data-store` in every analysis of every app. | PHI access is the user's standing permission. It is not tied to this image (item 1). | guide, design review |
| The working directory is a fresh per-analysis volume. Save & Exit uploads its contents to the analysis output folder in the user's Data Store. | Anything written under `~/data-store` leaves the session at Save & Exit, including the audit copy the image keeps there. | guide, design review |
| The owner can share a running analysis, and can press Extend, which adds 72 hours per click and is not bounded by the tool's time limit. | Item 3. | design review |
| The container log is shown to the analysis owner and saved to their Data Store. | The audit record is in the hands of the person it is about, and it contains command lines (item 4). | design review |
| A tool created through the admin API is public as soon as it exists. Tools created through the user API are private, capped at 16 GiB of memory and a 24-hour time limit, and flagged `restricted`. | The agent tool (GPU, `/dev/shm`) is public. Only the app is private (item 8). | guide, source |
| Images are pulled at every launch. | A tag that is pushed again changes the app without anyone editing the tool (item 6). | guide |
| Analyses get a default-deny ingress policy and an egress policy that allows DNS and `0.0.0.0/0` except the service network and a block-list. | Egress to the internet is open (item 2). | review |

## What CyVerse has to configure

In order of how much each one matters.

### 1. PHI collections readable only from Oubliette analyses

**Why.** This is the largest gap. A user who may read a PHI collection may read it from any VICE app, where they have a clipboard, a browser and `sudo`, and from any laptop with `gocmd`. Inside Oubliette they can copy it to any collection they can write, or with `gocmd` to another iRODS zone. Every control in the image is beside the point while the same data is one click away in an unrestricted app.

**What is needed.** Access to the PHI collections through a credential that exists only inside an Oubliette analysis, such as an iRODS ticket or a service account issued to the analysis, and not through the user's standing permission. Read-only where the work allows it.

**What the image does meanwhile.** Nothing that changes access. It records the `gocmd` and `cyverse-login` command lines. The agents' filesystem MCP server is rooted at `~/workspace`, not at the Data Store mount or the uploaded working directory.

**Check.** As a user who is authorised for a PHI collection: `gocmd ls <collection>` from a laptop and from an ordinary VICE app must fail, and from an Oubliette analysis must work. From the Oubliette analysis, `gocmd put` of a file into the user's own home collection must fail if the data is meant to stay put.

### 2. An egress allow-list for these tools

**Why.** The pod can reach the internet. The image removes browsers, `curl`, `wget`, the ssh client and sync tools, and points the package managers offline, but `python3 -c 'import socket ...'` or bash's `/dev/tcp` sends data anywhere. In the agent variant this is also the only thing that stops a modified agent client, or a second Ollama server started without `OLLAMA_NO_CLOUD`, from sending prompts off the pod.

**What is needed.** For pods of the two Oubliette tools: DNS to the cluster resolver, the iRODS catalog and transfer ports of the Data Store, and nothing else.

```yaml
# Example only. The namespace and the pod label are placeholders: use the
# namespace VICE analyses run in and a label the DE puts on analyses of the two
# Oubliette tools (mesa-kasm-oubliette, mesa-kasm-oubliette-agent).
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: oubliette-egress-allow-list
  namespace: <vice-namespace>
spec:
  podSelector:
    matchLabels:
      <oubliette-tool-label>: "true"
  policyTypes:
    - Egress
  egress:
    # DNS, cluster resolver only
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: kube-system
          podSelector:
            matchLabels:
              k8s-app: kube-dns
      ports:
        - protocol: UDP
          port: 53
        - protocol: TCP
          port: 53
    # CyVerse Data Store (iRODS): catalog port and the parallel-transfer range
    - to:
        - ipBlock:
            cidr: <address of data.cyverse.org>/32
      ports:
        - protocol: TCP
          port: 1247
        - protocol: TCP
          port: 20000
          endPort: 20199
```

Things that decide whether this works:

- **NetworkPolicies add up.** A pod is allowed whatever any policy that selects it allows. This policy narrows nothing while the per-analysis policy that allows `0.0.0.0/0` still selects these pods. That policy has to be left out for analyses of these tools.
- **The address has to be resolved when the policy is applied.** A NetworkPolicy takes addresses, not names. `getent ahosts data.cyverse.org` returned `206.207.252.35` from the build host on 2026-12-12; the prototype's file had `128.196.65.216`. Re-resolve it at apply time and whenever the Data Store moves, or use a policy engine that takes host names.
- **Other iRODS servers.** If the catalog server redirects transfers to resource servers at other addresses, each of them needs the same two port rules. CyVerse knows whether it does; this was not checked.
- **The sidecars share the pod.** A NetworkPolicy applies to a pod, not to a container. vice-proxy runs in the same pod, so whatever it needs to reach (Keycloak, DE services) has to be allowed too, and is then reachable from the session as well. Keep those rules to named in-cluster services. How the Data Store mount reaches iRODS (from the node or from the pod) decides whether the iRODS rule is needed for the mount or only for `gocmd`.
- **DNS is a channel.** A resolver that forwards any name to the internet can carry data out in queries, slowly. Restrict what the resolver answers for these pods if that matters.

**What the image does meanwhile.** Removal and offline package configuration, which are deterrence. It is built to work under the allow-list: `network.udp.public_ip: 127.0.0.1` in the KasmVNC policy stops Xvnc from querying public STUN servers at start (with the default `auto` it exits when none answers), the model is baked in, and the agents have telemetry, updates and web tools off.

**Check.** In a desktop terminal of an Oubliette analysis:

```bash
python3 -c "import socket; socket.create_connection(('example.org', 443), 5)"   # must fail
gocmd ls                                                                        # must work after cyverse-login
```

The desktop itself must still start and answer. Locally, `docker run --network none` shows that the image starts without any network.

`test-oubliette.sh` does that for both images, and the desktop answers on port 6901 without any network. The agent variant has no MCP server that needs the network: the MESA MCP server of the GPU base is not kept (one of its tools calls a web service), so iRODS is the only outside address either image needs.

### 3. No sharing, no Extend and no automatic upload for these tools

**Why.** Sharing lets a second person see PHI under the owner's name: the watermark and every audit line say the owner did it. Extend makes the DE time limit meaningless. Save & Exit uploads the working directory to the owner's Data Store without anyone deciding that those files may leave.

**What is needed.** For analyses of the two tools: sharing off, Extend off (or bounded by the tool's time limit), and no upload of the working directory at Save & Exit, or an upload into a collection that is itself approved for PHI. Preferably also: an analysis that exits non-zero ends instead of restarting.

**What the image does meanwhile.** It ends the session itself after 8 hours (`OUBLIETTE_MAX_SESSION`), as a reset. It allows one viewer at a time, so a shared viewer disconnects the owner; both connections are recorded. It cannot stop the upload: users are told to keep protected data in the approved collections, and the notice says the session is monitored.

**Check.** In the DE, the Share and Extend controls are absent or refused for an Oubliette analysis. After Save & Exit, the analysis output folder holds no copy of the working directory.

### 4. An audit sink off the pod, with retention

**Why.** The record is written by processes that run as the user, to a log the user can read, and it is saved to the user's Data Store. Kubernetes keeps one previous container instance, so ending the session twice drops the oldest part. Command lines can contain PHI, so the place the log ends up needs the same approval as the data.

**What is needed.** Container logs of these tools shipped as they are written to a store the session user cannot write or delete, with a retention period and named reviewers. Better still, the recording itself done outside the user's UID: a sidecar under another UID, or node-level process auditing, so that the session user can neither forge the logger's liveness nor attach to it. The lines to keep start with `MESA_AUDIT v1 `; each carries the user and the execution id. A way to map an execution id to an analysis and a user after the analysis is gone.

**What the image does meanwhile.** It prints the record on the container log and appends a copy to `~/data-store/.oubliette/audit.log` on the working-directory volume, which survives a container restart; the next `session_start` then says `restart: true`. Both copies are within the user's reach. The forwarder reports truncation or replacement of its input files and of the copy, and the session ends when it is killed or stopped. Records it keeps off the container log (a burst past the rate limit) are committed there first by count and SHA-256, so `verify-audit.py` shows whether the copy still holds them unchanged. It rate-limits what it prints; the kubelet rotates a container log at 10 MiB by default, so a session that prints more than that loses its oldest lines from the container log.

**Check.** In an Oubliette analysis run `echo oubliette-marker-<random>` in a terminal, end the session twice (`pkill Xvnc`, wait for the desktop to come back, repeat), then look for the marker in the log sink. It must be there. Today it should also be looked for in the Portal's Logs tab and in the saved `logs` folder, to learn what those keep.

This check has not been run on VICE.

### 5. Encryption at rest

**Why.** PHI is written to the working-directory volume (5 GiB or more per analysis), to the node's container storage (the home directory and `/tmp` are container root filesystem) and to the Data Store collections.

**What is needed.** Encrypted storage for the VICE working-directory volumes and node disks used by these tools, and for the iRODS resources that hold the PHI collections. Volumes deleted when the analysis ends.

**What the image does meanwhile.** Nothing. It cannot encrypt a volume it does not own.

**Check.** CyVerse states the storage class and the node disk encryption for the nodes these tools run on, and the resource that backs the PHI collections.

### 6. A tag-immutability rule on the Harbor repository

**Why.** VICE pulls the image at every launch. A DE tool names `harbor.cyverse.org/vice/mesa-kasm-oubliette:<tag>`; if that tag is pushed again, every later session runs an image nobody tested, with no change in the DE.

**What is needed.** A tag-immutability rule for `vice/mesa-kasm-oubliette` matching every tag. Push rights limited to the people and the CI account that publish it.

**What the image does meanwhile.** `make push`, `make push-agent` and the CI workflow refuse to push a tag that already exists, and only versioned tags are used. That stops accidents, not a direct `docker push`.

**Check.** `docker push` of an existing tag is refused by Harbor.

### 7. A GPU node pool for the agent tool

**Why.** The agent variant keeps prompts on the pod only because the model runs there. Without a GPU the model runs on the CPU and is too slow to use, which pushes people toward hosted models. The model is chosen to fit one 16 GB GPU.

**What is needed.** Nodes with the GPU model the tool requests (`NVIDIA-A16` in `de/tool-agent.json`) and capacity for the expected number of sessions, on a driver the image's Ollama supports (R550 or later for its CUDA 12 runner; older data-center drivers go through the base image's CUDA forward-compat). If PHI workloads must not share nodes with other analyses, a dedicated pool with a taint that only these tools tolerate.

**What the image does meanwhile.** The GPU base starts its desktop without a GPU, and its `mesa-gpu-check` reports the missing GPU; Oubliette ships its own version of that check.

Started without a GPU, the agent image comes up normally. The terminal banner says "no NVIDIA GPU visible: the local model runs on the CPU (slow); launch the app with a GPU", `oubliette-check` still reports the model as served, and the agents work at CPU speed.

**Check.** In an agent analysis, `oubliette-check` reports the baked model as served, and `ollama ps` shows it fully on the GPU after one prompt.

### 8. A decision about the public agent tool

**Why.** The agent tool needs a GPU request and a `/dev/shm` device, which only the admin tools API stores, and every tool created there is public. Any DE user can then build their own app on it and pass their own environment variables and arguments. The image is also public on Harbor.

**What is needed.** Either a way to keep an admin-created tool private to a team, or acceptance that the tool and image are public and that access rests on item 1.

**What the image does meanwhile.** It treats the launch environment as hostile: the entrypoint replaces it with a fixed one and drops arguments, and startup refuses to run without a valid `IPLANT_USER`. So someone else's app on this tool gets the same locked-down desktop, and nothing more. Both apps are private and are shared with a CyVerse team; the user tool is created through the user API and stays private.

**Check.** A DE account outside the team cannot see either app. It can see the agent tool, which is expected.

### 9. Lower priority, carried over from the prototype's notes

These were in `K8s_config.md` and still apply. None changes what a session user can do today.

| Item | Why | What the image does meanwhile | Check |
| --- | --- | --- | --- |
| `allowPrivilegeEscalation: false`, all capabilities dropped and the `RuntimeDefault` seccomp profile on the analysis container | Defence in depth if a setuid file or capability ever comes back with a base image | The lockdown removes them at build, and the test asserts it | `grep NoNewPrivs /proc/self/status` prints 1 in a session |
| A Kubernetes audit policy for `pods/exec`, `attach` and `portforward` in the VICE namespace, and a short list of people who may use them | An operator's `kubectl exec` is access to PHI that the image's record does not attribute to a CyVerse user | Very little. The program that `exec` starts directly is not recorded: the runtime starts it, not a process the command log is loaded in. Tested with `docker exec`: a direct `cat <file>` left no line. What that program starts is recorded, a `bash -c` string is recorded, and anything still running at the next 5-second sweep is recorded, all under the analysis owner's name. The Kubernetes audit policy is the only record of who did it. Not tested with `kubectl`. | CyVerse states who can exec into analysis pods and where that is logged |
| Image signature verification at admission, and a Harbor rule that blocks pulls of images with critical findings | The registry is the supply chain of every session | The base is pinned by digest, downloads are checksum-verified, and trivy scans the published tags weekly | An unsigned image under the same name is refused |
| Analysis volumes and logs deleted on a schedule the institution sets | Retention | Nothing | CyVerse states the schedule |

## Questions for the institution

No file in this repository settles these.

1. Is the CyVerse Data Store an approved location for this PHI, and which collections? Is there a business associate agreement or its equivalent that covers CyVerse?
2. Are the container log, the saved `logs` folder and the working-directory copy of the audit record approved places for PHI, given that command lines can contain it?
3. Who reviews the audit record, how often, and what do they look for? Without a reviewer the record is only forensic.
4. How long is the record kept, and who can delete it?
5. Who approves a person for access, who shares the app with them, and who removes them? The DE team that the apps are shared with is the access list for the app, not for the data.
6. Is a watermark that a user can avoid, and a record that a user can evade, acceptable for this data until items 1 to 4 are in place? If not, the images should not be used for it yet.
7. For the agent variant: is running a local language model over PHI inside the session acceptable to the data owner, given that prompts and answers are not recorded?
8. How often must the images be rebuilt to pick up security fixes? A published tag is frozen; its base is rebuilt weekly.
9. What happens when the 8-hour reset interrupts a long job? The limit is a build argument (`max_session` in the Makefile).
