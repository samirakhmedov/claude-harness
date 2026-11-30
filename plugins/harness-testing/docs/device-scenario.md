# Device test scenario

A spec or task whose host has a usable device driver contains a section headed `Device test scenario`. The `device-tester` agent reads that section (or a file of the same shape) and nothing else about the app. The section names no platform in this template; platform-specific commands belong in the `action` column of a step, where the project owns them.

When no usable driver exists on the host (`harness-lease drivers` shows none usable, or the host capability file has no usable driver), the section is replaced by one line, `Device test: DEFERRED (no usable driver)`, and the tester ends with the verdict `DEFERRED`. A missing driver is never a failure.

## Template

```markdown
## Device test scenario

- Driver kind: <name from `harness-lease drivers`, or "any usable">
- Build: <command run in the worktree, or "none">
- Artifact: <path of the installable file relative to the worktree, or "none">
- Launch target: <application id, URL or page the driver's `launch` accepts>
- Test pages: <directory relative to the worktree served with `serve`, or "none"; live sites are never opened>
- Thresholds: <allowed visual deviation per step, or "none">

| # | action | expected on screen (text the `ui` dump contains) | checkpoint |
|---|---|---|---|
| 1 | launch the target | <text of the first screen> | no |
| 2 | <what to do, or the exact command the project owns> | <text or state after the action> | yes |
| 3 | ... | ... | ... |

- Journey: <one sentence: the happy path these steps walk>
- Pass rule: every step reaches its expected text; a crash or fatal log line is BROKEN.
- DEFERRED rule: no usable driver, queue timeout, unreachable device, toolchain failure or an unsupported operation ends the test as DEFERRED with the reason.
```

## Rules for the author

- Keep the journey short: one happy path, at most ten steps.
- Write the expectation as text the compact `ui` dump contains, so the tester does not need screenshots; mark `checkpoint: yes` only where an image proves the result.
- A step that needs an input the driver interface does not provide (see `driver-interface.md`) carries the exact command in `action`; without it the tester reports the step as deferred.
- The result goes to `device/report.md` under the task directory; the verdict vocabulary is `WORKS`, `WORKS_WITH_DEVIATION`, `BROKEN`, `DEFERRED`, `STUCK`.
