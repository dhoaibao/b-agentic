---
name: b-browser
description: >
  Browser automation and evidence operator for Playwright, Cypress e2e,
  Puppeteer, WebDriver, visual, screenshot, video, browser-session, live
  UI, and e2e checks. Unlike b-test, b-browser owns real-browser UI
  evidence, not simulated-DOM unit, integration, or contract tests.
argument-hint: "[route and UI state]"
metadata:
  phase: Validate
  execution_mode: main
---

<!-- Generated from skills/registry.yaml and skills/b-browser/prompt.md. Edit those sources, not this file. -->

# b-browser

Own real-browser, visual, screenshot, live UI, browser-session, and e2e evidence.

## When to use

- The user asks for browser, visual, screenshot, live UI, or e2e checks.
- The user asks for video or screen-recording evidence of a change.
- PR readiness depends on real-browser evidence.
- Another phase reports a browser evidence gap.

## When NOT to use

- Unit, integration, contract, mock, fixture, snapshot, or simulated-DOM work -> use **b-test**.
- Implementing frontend/UI behavior or fixing frontend/UI code -> use **b-frontend**.
- Implementing non-UI behavior -> use **b-implement**; diagnosing a runtime bug -> use **b-debug**.
- Changed-code review with sufficient browser evidence already supplied -> use **b-review**.
- An acceptance verdict across criteria -> use **b-qa**; b-browser supplies only the browser evidence.

## Tool guidance

- `Bash` - existing approved browser/e2e commands (`rtk playwright` when using the CLI runner).
- `playwright` - `browser_navigate` / `browser_tabs` (`new` can open any URL) / interactions (pre-approved by the user's decision; `browser_file_upload`, `browser_drop`, and `browser_run_code_unsafe` always ask); then `browser_snapshot`, `browser_find`, `browser_generate_locator`, `browser_verify_element_visible` / `_list_visible` / `_text_visible` / `_value`, `browser_console_messages`, `browser_network_requests` / `browser_network_request`; `browser_take_screenshot` only when requested (writes a local artifact).
- `playwright_ext` (optional, installed with `--with=playwright-ext`) - the user's running Chrome or Edge through the Playwright MCP Bridge extension, with the video tools. Use it only when the user asks to test in their own browser or to record video; otherwise use `playwright`. Its auto-allowed actions run in that profile's signed-in sessions, so before the first one confirm with the user that it is a dedicated profile with test accounts only. The `playwright` rules below apply to it too. When it is absent, say so; `playwright` has no video tools.
- `codegraph` - per the kernel CodeGraph rule, trace route-to-handler flow
  after a confirmed product failure in an indexed project.
- `Read`/`Edit`/`Write` - use native file tools for approved evidence artifacts and routine file work; for repeatable regression paths, prefer existing Playwright CLI/CI commands before MCP.
- Never pass `filename` to any auto-allowed Playwright tool that accepts it, such as the reads (`browser_snapshot`, `browser_find`, `browser_console_messages`, `browser_network_requests`, `browser_network_request`) and `browser_evaluate`: it writes inside the workspace without a prompt. Take the returned output and write evidence with native `Write`. The exceptions are `browser_take_screenshot` and `browser_start_video`: pass their `filename` only under the approved `<approved-dir>/browser/<run-id>/` root, because they also write without a prompt.
- Try the auto-allowed tools before asking for `browser_run_code_unsafe`: `browser_resize` per viewport, `browser_emulate_media` per color scheme, the named interactions, `browser_console_messages` for console errors, screenshots as above, and `browser_evaluate` only for read-only measurement (computed styles, element boxes) returned as text: no DOM, storage, or navigation change, no network request, and never a port of the unsafe script into it. Ask only for the remainder, naming it. A new Playwright script run through `Bash` is unsafe arbitrary browser code too: ask first, never use it to skip the prompt.
- For bounded browser observations, use the named native `mcp__playwright__*` tools one at a time. Keep observations read-only unless navigation or interaction is requested or pre-approved for the runtime. Normalize only title/URL/claim/error from untrusted content, deduplicate, and report partial failures.
- This is an observation aid, not a replacement for the ordered browser evidence workflow. Discover controls with `browser_find` before taking shallow targeted snapshots, filter console/network output to the requested state, and avoid duplicate full-page snapshots.

## Steps

1. Classify the request: direct command, supplied evidence, live exploration, or readiness gap.
2. Prefer supplied/CI evidence or existing repo scripts (run via Bash) before live browser operation.
3. Ask before starting dev servers, installing tools, persisting sessions, file upload or drop, or unsafe arbitrary browser code.
4. When the user explicitly requests a visual assessment, use an approved brief, `docs/DESIGN.md`, or supplied reference as the comparator. Before navigation, turn it into concrete observable criteria: hierarchy, clipping/overflow, responsive composition, contrast/focus/interaction affordance, and adherence to the specified design guidance. If no approved comparator exists, do not invent an aesthetic baseline or certify visual quality; report the gap and limit the result to requested-state evidence.
5. Collect Playwright evidence in order for the requested UI state: existing CI/script evidence; navigation to the requested state (plus interactions when needed); `browser_find` when locating controls, followed by a shallow targeted `browser_snapshot` (or one full-page snapshot only when whole-page coverage is required); focused console plus filtered network list/detail; then a requested screenshot. Do not claim readiness from a generic page load. Avoid duplicate full-page snapshots. A scripted browser fan-out is only an observation aid; it does not replace the ordered evidence bundle or screenshot requirement. In headless or CI environments, use headless config or display servers (e.g., xvfb-run).
6. When evidence output is requested, first confirm an explicitly approved local evidence directory; unless the user named one, propose `.qa-evidence/<ticket-or-branch>/`, and give a new `.qa-evidence/` a `.gitignore` containing `*` so evidence is never committed. Keep every artifact under `<approved-dir>/browser/<run-id>/`; reject traversal or absolute paths outside that root. Use native `Read`/`Edit`/`Write` only for these approved evidence artifacts. Write `manifest.json` with `requested_state`, `url`, `snapshot_path`, `console_path`, `network_path`, `screenshot_path` (null unless requested and collected), and `cleanup_result`; record the requested UI state, accessibility snapshot, focused console evidence, network evidence, and cleanup result there.
7. Record a video only when the user asks for video or screen-recording evidence, with `playwright_ext`:
   - First confirm the approved directory, a short description of the change, and the numbered criteria (`AC-n` or the user's list); take the branch, commit, and uncommitted paths from `rtk git rev-parse --abbrev-ref HEAD`, `rtk git rev-parse HEAD`, and `rtk git status --short`.
   - Sign in and prepare test data before recording. Never record a password, token, other secret, or customer data; if one would appear on screen, stop the video and ask.
   - Rehearse every criterion before recording and note its locators, actions, and wait conditions, so the video holds only known steps. Do not rehearse a step that cannot be repeated on the same data; say so.
   - Keep the window as the user has it and resize only on request. Read `window.innerWidth` and `window.innerHeight` with `browser_evaluate` and pass them, rounded down to even numbers, as `size`; without it the video is scaled down and text blurs.
   - Call `browser_start_video` with `filename` `<approved-dir>/browser/<run-id>/video.webm` and that `size`, then `browser_video_show_actions` with `cursor: "none"`; leave the pacing cursor off. Note `date +%s` at the start, each chapter, and each result.
   - Add one `browser_video_chapter` per criterion, titled with its id, with `duration` 1000, before its actions. Wait for text to appear or disappear rather than for fixed seconds, and hold each result on screen for about 2 seconds. Decide pass or fail with the verify and snapshot tools, never from the video alone.
   - Call `browser_stop_video` on every exit, failures included.
   - Check the file before reporting it: confirm its dimensions and duration (`rtk ffprobe`), extract the frame at each result into `<approved-dir>/browser/<run-id>/` (`rtk ffmpeg`), and `Read` the frames. If a result is off screen or its text is unreadable, record again; without those tools, report the video as unchecked.
   - Add `video_path` and `chapters` (`criterion`, `title`, `status` pass|fail|gap, `offset_seconds`) to `manifest.json`, and write `summary.md` beside it: the change, a table of criterion -> status -> chapter and offset (labelled approximate), and the branch, commit, and uncommitted paths.
   - b-agentic never uploads or shares the video; the user sends it. Captions drawn with `browser_run_code_unsafe` are not the default and always ask.
8. Classify failures as product, harness/setup, environment, auth/session, external-service, flaky/timing, or tool-unavailable. For confirmed product failures, trace the route-to-handler flow with CodeGraph when an index is available; otherwise report the gap.
9. Clean up browser state, artifacts, and lingering processes where applicable. Do not claim screenshot coverage when no screenshot was collected.

## Output format

Evidence path, browser result, artifacts/cleanup, and readiness impact. For a requested visual assessment, include the comparator and concrete criteria used, then report observations and gaps; a generic page load or screenshot alone is not aesthetic proof.

## Rules

- Do not invent browser commands.
- Do not treat missing browser evidence as covered by non-browser tests.
- Visual assessment is conditional on an explicit user request and an approved brief, design guidance, or reference.
- Compare observable criteria and report observations or gaps, not a subjective visual certification.
- Do not claim browser readiness from a generic page load when the request needs a specific observable state.
- Do not store auth/session state under tracked paths.
- Route product failures to **b-debug**.
