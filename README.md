<img src="docs/icon.png" width="128" alt="Nightshift icon">

# Nightshift

A local-first, multi-agent job application pipeline that works overnight and hands you only the human steps in the morning.

Every night an orchestrator finds postings, screens them with a local LLM, tailors a one-page resume and a short cover letter, fills the application form in a real browser, and submits only when nothing needs a human. Everything it cannot finish goes into a short queue for you, and a morning report tells you what happened. A native SwiftUI macOS app is the control surface.

The language models run on your machine through [Ollama](https://ollama.com). Postings, answers, resumes and the database never leave it, except for the web requests needed to fetch postings and submit forms (and optional Composio calls for Indeed/Glassdoor/Google Jobs search and Gmail).

![Nightshift for Mac, Today screen](docs/screenshots/today-dark.png)

It was built with Claude Code, spec first: the design docs (`pipeline/DESIGN.md`, `mac-app/FEATURES.md`, `mac-app/schema.sql`) were written before the code, and the implementation was agent-assisted against them. It is a personal tool shared as a reference, not a polished product. Expect to adapt it.

## What it does

1. **Find.** Sources: public Greenhouse, Lever, Ashby, SmartRecruiters and Workable boards, itjobs.pt, Indeed/Glassdoor/Google Jobs through Composio (quota-limited), a list of spontaneous-application targets, and an optional browser "discovery" phase that visits local company sites.
2. **Dedupe** against the database, per-company limits and a seen-list.
3. **Screen.** Cheap rule filters in Python first (title, location, remote region), then a small local model returns a JSON decision `{apply, reason}` using the rules in `rules.yaml`.
4. **Tailor and write.** A larger local model picks and orders bullets from your master resume (it outputs bullet IDs plus allowed rewordings, so it cannot add facts), LaTeX builds a one-page PDF, and a checker must pass. A short cover letter is written from your profile only.
5. **Apply.** Per-ATS Playwright adapters fill the form from `profile.json`. A **pre-submit gate** audits required fields right before the click. Anything unanswered, any CAPTCHA, any sign-in wall, any error: the run stops and queues the item with a reason.
6. **Human-in-the-loop queue.** Queued items carry a fill plan. A browser extension fills the form when you open the link, including fields inside web components and repeating Experience/Education entries on SmartRecruiters; queued items without a saved plan get a label-matched plan from your profile and recorded answers, filling only empty fields. You do the human check and press Submit yourself.
7. **Report.** The Gmail pass labels job emails and classifies replies (interview, assessment, rejection, received). `morning_report.py` writes a markdown and HTML report and can email it.

## Architecture

```mermaid
flowchart LR
  L[launchd 01:00] --> RN[run_night.py<br/>orchestrator]
  subgraph Sources
    ATS[ATS boards<br/>Greenhouse Lever Ashby<br/>SmartRecruiters Workable]
    IT[itjobs.pt]
    CO[Composio job search]
    DI[Discovery agents<br/>browser]
  end
  ATS & IT & CO & DI --> RN
  RN --> SC[screen.py<br/>screening agent<br/>small local LLM]
  SC --> TL[tailor.py + letter.py<br/>writing agents<br/>larger local LLM]
  TL --> AP[apply/*<br/>Playwright adapters]
  AP --> GATE{pre-submit gate}
  GATE -- all answered, no human check --> SUB[Submit + confirmation]
  GATE -- CAPTCHA, sign-in, unknown question, error --> Q[Human queue<br/>todo_kind + fill plan]
  Q --> EXT[Browser prefill extension<br/>local server 127.0.0.1:8765]
  EXT --> YOU[You solve the check and press Submit]
  OL[(Ollama)] -.-> SC
  OL -.-> TL
  DB[(SQLite WAL<br/>state/jobs.db)]
  RN <--> DB
  AP --> DB
  Q --> DB
  DB --> MR[morning_report.py<br/>md + HTML + email]
  DB <--> APP[SwiftUI macOS app<br/>control surface]
  EXT <--> DB
```

One SQLite file (`pipeline/state/jobs.db`, WAL mode) is the shared store. The schema contract is `mac-app/schema.sql`; `jobsdb.py` applies it idempotently. The Python pipeline writes runs, applications, events, questions, fill plans, emails and replies. The Mac app reads everything, writes only your edits (statuses, answers, snoozes), starts runs with `run_night.py --trigger app`, and stops them with SIGTERM to the PID stored in `runs`. `tracker.xlsx` is only an export of the `applications` table.

## Nightly flow

1. launchd starts `run_night.py` at 01:00 (plist included, not loaded until you run `install_schedule.sh`). Health checks run first; Ollama is started if needed.
2. Sources return postings; the dedupe and rule filters cut most of them.
3. The screening agent decides apply or skip with a one-line reason. Skips are stored.
4. For accepted postings the writing agents produce the resume PDF and letter.
5. The apply adapter fills the form and runs the pre-submit gate.
6. Result is `submitted`, `needs_you` (with a `todo_kind`: human_check, sign_in, question, email_approve, apply_by_hand, check_went_through) or `skipped`.
7. Gmail pass, XLSX export, health refresh, morning report.

Dry run is the default. A run only submits with `--live`.

## Guardrails

These are in code, not in a prompt:

- Never solves or bypasses CAPTCHAs or human checks (reCAPTCHA, hCaptcha, Turnstile, DataDome and generic "verify you are human" pages are detected and the page is left untouched). The extension never clicks Submit and never touches CAPTCHA widgets.
- Never automates LinkedIn, and never automates Indeed Easy Apply. Those postings go to the human queue.
- Per-company rate limits: 1 application per company per run, 2 per 30 days by default (`company_limit` in rules), plus any stricter limit stated on the form.
- Answers come only from `profile.json` and the master resume. An unknown required question may be mapped to a saved answer by the small model; low confidence means the item is queued. It never guesses.
- Resume rewordings may only use numbers and facts already in the master entry.
- Spontaneous emails: capped per night, never sent twice to the same address.
- Sign-in or account pages are queued, not worked around.

## The Mac app

Nightshift for Mac (`Nightshift.app`, built from the `JobPipeline` Xcode target) is a native SwiftUI app that uses GRDB for SQLite access. Screens: Today, To-do (with a focus mode for clearing a queue quickly), Applications with an inspector, Replies, Emails, Companies, Discovery, Runs, Stats and Settings, plus a menu bar item. See `mac-app/FEATURES.md`. All screenshots below are rendered from a synthetic fixture database (`mac-app/JobPipeline/Fixtures/make_fixture.py`); company names are public employers, everything else is made up.

| | |
|---|---|
| ![To-do](docs/screenshots/todo-dark.png) | ![Applications](docs/screenshots/inspector-dark.png) |
| To-do queue (dark) | Applications with inspector (dark) |
| ![Run detail](docs/screenshots/runs-light.png) | ![Today light](docs/screenshots/today-light.png) |
| Run detail (light) | Today (light) |
| ![Focus mode](docs/screenshots/focus-light.png) | ![Replies](docs/screenshots/replies-light.png) |
| Focus mode (light) | Replies (light) |

More in `docs/screenshots/` (light and dark variants of each screen).

## Quick start

Requirements: macOS, Python 3.11+, [Ollama](https://ollama.com), a LaTeX install for resume PDFs, and a Chromium- or WebKit-based browser that can load an unpacked extension. For the app: Xcode and [xcodegen](https://github.com/yonaskolb/XcodeGen).

```sh
cd pipeline
./setup.sh                                  # venv, requirements, Playwright Chromium
ollama pull gpt-oss:20b                     # the default for both models; set SCREEN_MODEL to something smaller if you like
cp .env.example .env                        # COMPOSIO_API_KEY is optional; empty skips that source
cp rules.example.yaml rules.yaml            # your screening rules (code falls back to the example if missing)
cp companies.example.yaml companies.yaml    # ATS boards and spontaneous targets (same fallback)
cp profile.example.json ../profile.json     # your facts; the only source for form answers
.venv/bin/python jobsdb.py init
.venv/bin/python run_night.py --dry-run --limit 3 --sources ats,itjobs
```

Things this repo does not ship and you must provide:

- `../resume/main.tex`, your master resume in LaTeX (`common.py` expects `<root>/resume/main.tex`).
- `../skills-inventory.md`, the list of skills you really have (appended to the screening prompt).
- Helper scripts `check_tailored.py` and `tracker.py`, which `common.py` currently looks up under `~/.claude/skills/internship-application/scripts`. They belong to a separate Claude Code skill and are not in this repo, so the tailoring step and the legacy tracker call need your own replacements or a patched `SCRIPTS` path.

Schedule and extension:

```sh
./install_schedule.sh        # installs the two launchd jobs, substituting this checkout's path into the plist
```

Browser extension: in Chrome-style browsers open `chrome://extensions`, turn on Developer mode, Load unpacked, pick `pipeline/extension`. Links from the app open in your default browser. Start the local plan server with `.venv/bin/python prefill/server.py` (127.0.0.1:8765).

Mac app:

```sh
cd mac-app/JobPipeline
xcodegen generate                       # creates JobPipeline.xcodeproj from project.yml
python3 Fixtures/make_fixture.py        # synthetic sample.db and sample folder, no real data
./run-fixture.sh today dark             # run the Debug build against the fixture, never your real DB
```

The app looks for your data under `~/job-search` by default; change it in Settings or with `JOBPIPELINE_ROOT`. The app's schedule toggle copies the plist as it is, so edit the placeholder paths in `pipeline/com.marco.jobpipeline.plist` first if you use that route instead of `install_schedule.sh`.

## Repo layout

```
pipeline/
  run_night.py          orchestrator
  sources/              ATS, itjobs.pt, Composio, spontaneous targets
  screen.py             screening agent (rules + small LLM)
  tailor.py letter.py   resume and cover letter agents
  apply/                Playwright adapters per ATS + shared base with the pre-submit gate
  discover/             browser discovery agents
  prefill/              local server that serves fill plans
  extension/            MV3 prefill extension (logs its steps to the local server for debugging)
  email_apply.py        spontaneous email drafts and sending
  gmail_pass.py         label and classify replies
  jobsdb.py             SQLite store, import/export, CLI
  llm.py                Ollama client
  composio_client.py    minimal Composio MCP client
  morning_report.py     markdown + HTML report
  health.py             health checks written to the kv table
  rules.example.yaml companies.example.yaml profile.example.json .env.example
  DESIGN.md README.md   design notes and operating notes
mac-app/
  schema.sql            database contract shared by Python and Swift
  FEATURES.md           app spec
  JobPipeline/          SwiftUI app (project.yml, Sources/, Fixtures/, run-fixture.sh, snap.sh)
docs/screenshots/       fixture-rendered screenshots
```

## Known limits

- Single user, single machine, macOS only (launchd, Keychain-free but Mac-path assumptions in places).
- Sending email with attachments is not implemented through Composio; the pipeline drafts and queues.
- Discovery scrapers for Portuguese job sites are best effort and need selector upkeep.
- Defaults (Porto/Braga, Portuguese and English job boards) reflect the author's search. Change `rules.yaml`.

## License

MIT, see `LICENSE`.
