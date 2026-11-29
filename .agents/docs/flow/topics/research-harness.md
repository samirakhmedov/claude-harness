# Topic: harness (sbx environment plan)

The file name `research-harness.md` and the number `04` are fixed by the flow file map (conventions section 14). The topic now plans the sbx environment: what the VM needs to build and run the task. The macOS sandbox profile is legacy and is covered only in the legacy section at the end.

## Purpose

Produce the environment plan for the sbx microVM: the kit or provisioning manifest, the network policy host list, ports and `host.docker.internal`, resources, the host emulator if one is needed, and the decision for each tool the task needs. Every entry is a concrete `sbx` command or a manifest line that the owner or the orchestrator can apply.

## Where this topic runs

- On sbx this topic runs inside the VM (`location=sandbox`) in `flow-research`, when the scope marks it needed. Measurements, downloads and checksums are taken there, on hosts the sbx policy allows.
- Owner-side (`flow-init`, legacy, `--legacy-macos`) the topic reads documentation pages only. Nothing is downloaded or measured there.
- Facts that cannot be verified yet are marked `provisional` and recorded in `research/needs-delta.md` as the exact `sbx policy allow network <host>` line for the owner.

## Sections of the output

Write `research/04-harness.md` with these sections, in this order.

1. **Kit and provisioning manifest.** Tools and artefacts go into `resources/sbx/provision/` (`apt-packages.txt` for apt packages, `tools.lock` for `name url sha256 dest` artefacts, replayed by `provision.sh`). The optional kit lives in `resources/sbx/kit/`. Name the file and the line each item adds. Installs run only through `sudo` inside the VM, as allowed by `sudo-guard.sh`.
2. **Policy host list.** One line per host: `sbx policy allow network <host>`. A host that serves only in the install window is marked as such. Baseline hosts (`api.anthropic.com`, `claude.ai`, `claude.com`, `platform.claude.com`) are not repeated. Never invent a registry host; take it from the official documentation of the tool, or mark it `provisional`.
3. **Ports and `host.docker.internal`.** A service on the host is reached from the VM at `host.docker.internal:<port>`, not `localhost` or `127.0.0.1`. Each such port needs `sbx policy allow network localhost:<port>`. The VM listens on `0.0.0.0` when a service must be published to the host.
4. **Resources.** Record the disk, memory and CPU the task needs. A larger root disk is set at creation with `DOCKER_SANDBOXES_ROOT_SIZE=<size>` (owner step). Measure the figure in the VM and cite the measurement; do not estimate.
5. **Host emulator.** When the task needs an emulator, it runs on the host. The VM reaches it through `host.docker.internal` with the policy rule from section 3. State the owner command (`resources/sbx/OWNER-RUNBOOK.md`) and mark it DEFERRED until the owner runs it.
6. **Tool decision tree.** For each tool, take the first arm that works, in this order, and record which arm was chosen and why:
   1. distro package for arm64 (apt, recorded in `apt-packages.txt`);
   2. upstream aarch64 release asset, pinned, with its sha256 in `tools.lock`;
   3. build from source, with the toolchain it needs listed in the manifest;
   4. JVM or script variant of the tool, when it runs on the same platform;
   5. `--platform linux/amd64` container, only after measuring that the arm64 arms fail and that the emulation cost is acceptable;
   6. the host, through a policy rule and a port (section 3);
   7. DEFERRED, with the exact command that would verify the arm.

## Required questions

- Which tools does the task need, and which can come from an apt package, an upstream asset or a script (CLI first)?
- Which hosts does the task need at run time (documentation, APIs), and which only in the install window (registries, downloads)?
- Which local ports or host services does the task need?
- How much disk, memory and CPU does a measured build need?
- Which needs are optional and can be dropped?

## Output template

`research/04-harness.md` with the sections above. Each section has a table or a list whose rows carry: item, kind (cli, host, port, resource, permission), reason, source (documentation URL with retrieval date, or file path), status (`verified`, `provisional` or `DEFERRED`), and the `sbx command` line that applies it.

## Rules for the agent

- Default to the smallest environment: leave a host, port or package out unless a need in `research/needs.md` or the brief names it.
- Justify every widening (a host, a port or a permission) in its row.
- Never put secrets, tokens or credentials in a manifest or a policy line.
- Write only under `research/` and `resources/sbx/provision/` (the manifest files named in the part); never write a profile file.
- A decision that depends on research that runs later stays provisional and says so.

## Depth knobs (light/standard/deep)

| tier | scope |
|---|---|
| light | Sections 2 and 6 for the tools the brief names; the baseline resources. |
| standard | All sections; each tool row carries a source and a status; measurements taken in the VM. |
| deep | Standard plus, per tool, the alternatives that avoid a widening, the measured figures for each arm of the decision tree, and a list of dropped optional needs. |

## Sources to cite

Official sbx documentation (policy, troubleshooting, development workflow), `resources/sbx/OWNER-RUNBOOK.md`, `resources/sbx/provision/` files, and the official documentation of each requested tool.

## Legacy macOS profile (`--legacy-macos` only)

Not used on sbx. Kept for the legacy owner-side path.

- The profile is a `KEY=value` file for the legacy `agent-sandbox.sh`, limited to the twelve keys `TASK_SUMMARY`, `TOOLS_BREW`, `TOOLS_NPM`, `TOOLS_PIP`, `ALLOW_DOMAINS`, `INSTALL_DOMAINS`, `ALLOW_BROWSER`, `ALLOW_SIMULATOR`, `ALLOW_GUI`, `STRICT_DNS`, `STRICT_TRUSTD`, `EXTRA_LOCAL_PORTS` (alias `AGENT_LOCAL_PORTS`). Limits: 4096 bytes, 64 lines, 32 items per list. Flags take `0` or `1`; hosts have no leading dot.
- The proposal is written to `harness/profile.proposed` and pre-checked with `resources/user-agent/tests/profile-check.sh FILE` (exit 0 accepted, 1 rejected, 3 parser unavailable: DEFERRED with this exact command).
- The owner runs the legacy consent steps described in `.agents/docs/flow.md` ("Legacy macOS sandbox"). Agents never run `agent-sandbox.sh` or any elevated command.
- Ports in the ephemeral range (49152-65535) are outbound only; say so in the consent summary when a proposal includes them.
