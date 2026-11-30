# Overnight job-application pipeline

## What it does (plain language)
Every night at 01:00 it looks for software / data / QA / AI jobs in Porto, Braga and remote-PT/EU, throws away the
ones that do not fit you, writes a tailored one-page resume and a short cover letter for the ones that do, fills the
application form in a browser and submits it **only if nothing needs a human**. Everything it cannot finish goes on a
morning list. All local: the language models run in Ollama on this Mac.

Flow: **discover** (optional 30-60 min browsing of Porto/Braga employers) -> **find** (Greenhouse, Lever, Ashby,
SmartRecruiters, Workable APIs, itjobs.pt, Indeed via Composio) -> **dedupe** (the database `applications` table, jobs.txt, state/seen.json)
-> **screen** (rules in `rules.yaml`, then qwen2.5:7b) -> **tailor** resume (gpt-oss:20b picks bullets from your master,
`check_tailored.py` must pass, one retry, then a safe fallback) + **letter** -> **apply** (Playwright) -> **database row**
(submitted / needs_you + todo_kind / skipped) -> **morning report** `reports/<date>.md` + `.html` (emailed as HTML).

Job folders: `Applications/<date> <Company> - <Role>/` (live runs). Dry runs write to `pipeline/dry-run/` instead and
never create application rows (their events are stored run-level in the DB).

## The database (single source of truth)
Everything lives in ONE SQLite file, `state/jobs.db` (WAL, busy_timeout 5000, foreign_keys ON). The schema contract is
`../mac-app/schema.sql` (applied idempotently by `jobsdb.py`); the SwiftUI Mac app reads and writes the same file.
`tracker.xlsx` is now only an EXPORT of the `applications` table (same 16 columns as before); never edit it by hand.

```
.venv/bin/python jobsdb.py init                     # create / upgrade jobs.db
.venv/bin/python jobsdb.py import-legacy [--dry]    # one-time + idempotent: tracker.xlsx, results-*.jsonl, plans, gmail, discover, emailed, quota
.venv/bin/python jobsdb.py export-xlsx              # regenerate ../tracker.xlsx (old file copied to ../_old/ first when it differs from our last export)
.venv/bin/python jobsdb.py apply-standard-answers   # questions with save_as_standard=1 -> profile.json savedAnswers, flag cleared
.venv/bin/python jobsdb.py summary                  # row counts
.venv/bin/python health.py                          # refresh kv health (ollama, composio.quota, prefill_server, schedule, last_run, gmail)
```
What each run writes: a `runs` row at start (mode, `--trigger schedule|manual|app`, pid, `progress` JSON updated at every step/posting,
`sources_detail`, `counts`, `composio_calls`, final status succeeded/failed/stopped; SIGTERM/SIGINT end the run cleanly as `stopped`);
live runs also write `applications` (every screened posting, skipped ones included), `events` (found, screened/skipped, tailored, filled,
submitted/queued/error, emailed), `questions` (one per unanswered required field), `prefill_plans`, `emails`, `replies`, `discovery`.
Dry runs write the run row and run-level events only (application_id NULL), so dedupe and the To-do list stay clean.
Queue reason -> `todo_kind`: CAPTCHA/Turnstile/hCaptcha/DataDome -> human_check; sign-in/account -> sign_in; unanswered required fields -> question;
Indeed-only or pipeline error -> apply_by_hand; "clicked submit, no confirmation" -> check_went_through; drafted email -> email_approve.
At run start: health + `apply-standard-answers`. At the end of a live run: `export-xlsx`, health, morning report.

How the Mac app integrates: it opens `state/jobs.db` directly (reads everything, writes user edits: statuses, answers, `snoozed_until`,
`save_as_standard`, `replies.seen`, `app.*` kv keys), starts runs with `run_night.py --trigger app ...` and watches `runs.progress`,
stops them with SIGTERM to `runs.pid`, and calls `jobsdb.py export-xlsx` (debounced) after its own edits. The Chrome extension's local
server (`prefill/server.py`) serves plans from `prefill_plans`, sets `last_served_at` and writes kv `extension.last_ping_at`.

## Morning email
`morning_report.py` builds the report from the database as plain text (`reports/<date>.md`) and HTML (`reports/<date>.html`, styled like the app:
grey canvas, white rounded cards, status pills, dark-mode block) and sends a multipart/alternative mail (Gmail API through Composio's proxy;
falls back to HTML-only via GMAIL_SEND_EMAIL). Spontaneous application emails to companies stay plain text.
`morning_report.py --dry-run --email --test` sends ONE "[PIPELINE TEST]" mail to you.

## Setup (once)
```
cd nightshift/pipeline
./setup.sh                       # venv + requirements + playwright chromium
ollama pull gpt-oss:20b && ollama pull qwen2.5:7b
```
Composio (optional, for Indeed search): put your key in `pipeline/.env` as `COMPOSIO_API_KEY=...` and connect the
`job_search` toolkit in Composio. With an empty key that source is skipped with a log line. The key is never printed.
Config in `.env`: `OLLAMA_HOST`, `SCREEN_MODEL`, `WRITE_MODEL`, optional `DISCOVER_MINUTES` (45), `DISCOVER_WORKERS` (3),
`HEADLESS=0` to watch the browser.

## Test it (dry run - fills forms, never submits, writes no tracker rows)
```
.venv/bin/python run_night.py --dry-run --limit 3 --sources ats,itjobs,composio
.venv/bin/python run_night.py --dry-run --limit 3 --discover-minutes 5      # include the browsing discovery
```
Read `logs/<date>.log` and `reports/<date>-dryrun.md`; the run is also in the database (`sqlite3 state/jobs.db 'select * from runs order by started_at desc limit 1'`). Dry runs are the default; `--live` is required to submit.
Flags: `--trigger schedule|manual|app`, `--limit N`, `--sources ats,itjobs,composio,discover,spontaneous`, `--only-url URL`, `--no-browser`.

## Turn on the schedule
```
./install_schedule.sh     # copies the 2 plists to ~/Library/LaunchAgents and loads them (nothing is loaded until you run this)
sudo pmset repeat wakeorpoweron MTWRFSU 00:55:00   # optional: wake the Mac for the 01:00 run
```
`com.marco.ollama` keeps `ollama serve` alive (if the Ollama menu-bar app already runs it, the extra process just exits).
The Mac must be on power and not shut down; `caffeinate` keeps it awake during the run.

## Pre-fill extension (for queued applications)
Queued forms (CAPTCHA, sign-in, unknown question) are saved as fill plans in the `prefill_plans` table (and `prefill/plans/<date>.json`).
1. Chrome -> `chrome://extensions` -> turn on Developer mode -> **Load unpacked** -> pick the `pipeline/extension` folder.
2. The morning report starts the local server (`prefill/server.py`, 127.0.0.1:8765). To start it by hand:
   `.venv/bin/python prefill/server.py`. `http://127.0.0.1:8765/` lists today's plans.
3. Click a link in the morning report. The extension fills the fields, attaches the PDFs, ticks listed boxes,
   outlines anything it could not fill in orange and shows "Filled - do the human check and Submit". You do the
   human check and press Submit yourself: the extension never clicks Submit and never touches CAPTCHA widgets.

## Guardrails (hard-coded)
- Never solves or bypasses CAPTCHAs/human checks (detected -> queued with the URL, page left untouched).
- Never uses LinkedIn; never automates Indeed Easy Apply (Indeed postings go to the morning list).
- Answers only from `profile.json` and the master resume. Unknown required question: the small model may map it to a
  saved answer; low confidence -> queue. Never guesses.
- Sign-in / account pages -> queue. Skips companies in `skipCompanies`. Max 2 applications per company per 30 days (rules.yaml company_limit), 1 per company per run, plus any limit the form states.
- Resume text comes only from master bullets (numbers in rewordings must already exist in that entry).
- Dry run is the default.

## Known limits / TODO
- Email-only targets: the pipeline builds the package and `email-draft.txt` and lists "email to send" (subject
  "Candidatura espontânea – Developer (Marco Barbosa)"). Sending with attachments is a TODO (Composio Gmail cannot read local files).
- The Gmail pass records replies in the DB and moves an application to interview/assessment/rejected when a reply clearly says so (keyword based).
- Discovery: IEFP/net-empregos/sapo/teamlyzer pages are scraped best-effort and may need selector tweaks; no web-search API is wired in.
- Composio response shape for the Indeed tools is parsed defensively; check the log on the first real run.
- Ashby Yes/No buttons, radio groups and the Location combobox are filled; other custom dropdowns still queue.
