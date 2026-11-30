# Overnight job pipeline — design

Goal: run unattended overnight on the MacBook (M5 Pro, 24 GB), find software jobs in Porto/Braga/remote-PT/remote-EU,
tailor a resume per posting, apply wherever no human check is needed, and leave a short morning list for the rest.

## Components

| Piece | What it is | Model use |
|---|---|---|
| `run_night.py` | Orchestrator, started by launchd at 01:00 | none |
| `sources/` | Job finders: Composio `job_search` (Indeed, Glassdoor, Google Jobs; LinkedIn results dropped), Greenhouse/Lever/Ashby/SmartRecruiters/Workable public APIs, itjobs.pt | none |
| `screen.py` | Reads a posting, decides apply / skip using rules in `rules.yaml` | qwen2.5:7b (JSON output) |
| `tailor.py` | Picks + orders bullets from `resume/main.tex`, rewords only existing lines, builds PDF with LaTeX, runs `check_tailored.py` | gpt-oss:20b or qwen3:14b |
| `letter.py` | Short cover letter from master + profile facts only | gpt-oss:20b |
| `apply/` | Playwright adapters per site (greenhouse.py, lever.py, ashby.py, smartrecruiters.py, workable.py, generic_form.py) | qwen2.5:7b only to map unusual questions to `profile.json` answers |
| `email_apply.py` | For email-only companies: Gmail API send with the approved template | none |
| `tracker.py` (existing) | Logs every posting and outcome to `tracker.xlsx` | none |
| `morning_report.py` | Builds `morning.md` + emails it to you | none |

## Nightly flow

1. **01:00 start** — launchd runs `run_night.py`; it checks Ollama is up (starts `ollama serve` if not).
2. **Find** — each source returns postings (title, company, location, URL, description). Dedupe against
   `tracker.xlsx` and `jobs.txt` (same URL, job ID, or company+title). Typical: 100–300 new postings.
3. **Screen** — qwen2.5:7b gets the posting + `rules.yaml` (junior–mid, software/data/QA/AI, PT or remote-EU,
   no 5+ years in a core stack you lack, no senior/lead) and returns `{apply: bool, reason}`. Skips are logged.
4. **Resolve apply route** — follow the posting to the real application: company ATS link (Greenhouse etc.),
   company form, or email. Indeed Easy Apply–only postings → straight to the morning list (never automated).
5. **Tailor** — the bigger model selects bullets from the master (it can't invent facts: output is IDs of master
   bullets + allowed rewordings), LaTeX compiles a one-page PDF, `check_tailored.py` must pass or it retries once,
   then falls back to a generic tailored resume.
6. **Apply** — Playwright opens the form in a real Chrome profile, the site adapter fills known fields from
   `profile.json`, attaches the PDF + letter. Unknown required questions → model maps to a saved answer; if
   confidence is low, STOP and queue.
7. **Submit or queue** — no CAPTCHA and all answers known → submit, capture the confirmation text/screenshot.
   CAPTCHA, sign-in, unknown question, or any error → save the filled state + URL to the morning queue.
8. **Log** — every posting gets a tracker row: Submitted / Queued (why) / Skipped (why), plus its folder
   (`Applications/<date> <Company> - <Role>/` with resume, letter, record).
9. **Gmail pass** — Composio Gmail: label job emails "Job Applications", flag interview invites/rejections/tests.
10. **07:30 morning report** — `morning.md` + email: X submitted, Y waiting for your click (numbered, with
    links and what to do), Z skipped, replies received.

## Guardrails (fixed, not configurable by the model)
- Never solve or bypass CAPTCHAs; never automate LinkedIn or Indeed Easy Apply.
- Form answers only from `profile.json` / master resume; unsure = queue, never guess.
- Max N applications per company per week; skip companies in `skipCompanies`.
- Dry-run mode (`--dry-run`) fills but never submits, for testing.

## Needs from the user before first run
- Ollama running; `ollama pull gpt-oss:20b` (or qwen3:14b).
- Composio API key + `job_search` toolkit connected (RapidAPI plan).
- A dedicated Chrome profile for the pipeline, signed out of nothing important.
