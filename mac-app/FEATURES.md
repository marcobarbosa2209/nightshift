# Job Pipeline — macOS app: feature spec

A small, native, good-looking Mac app on top of an existing overnight job-application pipeline. The app is the
control room: see every run, every application and every link, and clear the short list of things only the user
can do (CAPTCHAs, sign-ins, unknown questions, emails to approve). It never applies or submits anything by itself.

- **Platform:** macOS 15+, Apple Silicon. Native SwiftUI (recommended: smallest footprint, native look, menu bar
  support, no web runtime). Target: < 30 MB app, < 100 MB RAM idle, instant launch.
- **Single user, local only.** All data lives in files on this Mac; no server, no account.
- **Language of UI:** English. Job data is mixed Portuguese/English.

---

## 1. Context: what the pipeline does (so the app can show all of it)

Python pipeline in `job-search/pipeline/`, started nightly at 01:00 by launchd (or by hand):

1. **Find** postings from: company ATS boards (Greenhouse, Lever, Ashby, SmartRecruiters, Workable), itjobs.pt
   (Porto/Braga), Indeed/Glassdoor/Google via Composio (monthly API quota), spontaneous-application targets, and an
   optional **discovery** phase where browser agents visit Porto/Braga company sites looking for IEFP internships,
   careers pages and CV emails.
2. **Dedupe** against the tracker and previously seen postings; per-company limits (1 per run, 2 per 30 days, plus
   limits stated by the company, e.g. "2 applications per 90 days").
3. **Screen** each posting with a local LLM (Ollama) → accept / skip with a one-line reason.
4. **Tailor** a one-page resume PDF + cover letter per accepted posting (local LLM + LaTeX).
5. **Apply**: fill the form in a browser. Submit only when every required field is answered and there's no
   human check. Otherwise **queue** it with a reason and save a **prefill plan** (fields, values, files) that a
   Chrome extension uses to fill the form instantly when the user opens the link.
6. **Email** spontaneous applications (Gmail via Composio, max 5/night, never twice to the same address).
7. **Gmail pass**: label job emails, classify replies (interview, assessment, rejection, received, other).
8. **Morning report** (markdown + email): submitted, waiting for you, emails to send, skipped, replies.

Outcomes per posting: **Submitted · Queued/Needs you · Ready to submit · Skipped · Error**.
Queue reasons include: reCAPTCHA/hCaptcha/Turnstile, sign-in/account required, unanswered required question(s),
bot protection (e.g. DataDome), Indeed Easy Apply only, email to send, "clicked submit but no confirmation seen",
pipeline error.

---

## 2. Screens & features

### 2.1 Today (home)
The first thing the user sees each morning.
- Big count of **things to do**, split by type: human checks (CAPTCHA), sign-ins, questions to answer, emails to
  approve, apply-by-hand (Indeed Easy Apply / errors), "check if it went through".
- **Last run card**: date/time, live or dry run, duration, fetched → new → screened → accepted → submitted /
  queued / skipped / errors, and a link to the run.
- **Next run**: scheduled time, schedule on/off.
- **New replies** from companies (interviews and coding tests highlighted first).
- **Health strip**: Ollama running? models present? Composio quota left (e.g. 89/100 this month), prefill server
  running?, Chrome extension reachable?, last run succeeded?
- Primary button: **Start working through to-dos** (opens the first item; see 2.2 "Focus mode").

### 2.2 To-do (action inbox)
Every queued item that needs the user, newest first, grouped by action type.
- Row: company logo/initial, role, location, reason (plain words), age, deadline if any, source.
- Actions per item:
  - **Open application** → opens the URL in Chrome (the extension pre-fills it; app shows "Pre-fill ready" when a
    plan exists).
  - **Mark submitted** (asks for optional confirmation note) · **Mark skipped** (reason) · **Snooze**.
  - **Open folder** in Finder · **Preview resume** (PDF) · **Preview cover letter** · **Copy answers** (the drafted
    answers to the form's questions, one click per answer).
  - For "unanswered question": show the question text + options and let the user answer once; offer **Save as
    standard answer** so the pipeline knows it next time (writes to profile `savedAnswers`).
  - For emails: show To / Subject / Body / attachment, **Approve & send**, **Edit**, **Discard**.
- **Focus mode**: one item at a time, big "Open", then "Done ✓ / Skip / Later", auto-advance to the next. Designed
  to clear 10 CAPTCHAs in two minutes.
- Bulk select → mark skipped / snooze.

### 2.3 Applications (everything ever processed)
Table of all tracker rows (≈ 100 today, will grow to thousands).
- Columns: ID, date, company, role, type (job / internship / IEFP internship / spontaneous), location, work mode
  (on-site / hybrid / remote), status, status updated, next step, interview date, source, deadline.
- **Filters**: status (multi), type, source, location/city, remote, date range, company, has reply, has interview,
  deadline soon. **Search** across company/role/notes. Saved filter presets ("Waiting on me", "Interviews",
  "This week", "IEFP").
- Sort by any column; group by company or by day.
- Status chips with colours; inline status change.
- **Detail view** (side panel or sheet):
  - Header: company, role, status, posting link (open), application link (open), folder (open).
  - Tabs: **Posting** (job description), **Resume** (PDF preview + "what was changed" notes), **Cover letter**,
    **Form record** (what was entered on each page), **Screenshots** (filled form, confirmation page),
    **Timeline** (found → screened → tailored → filled → submitted/queued → replies), **Emails** (Gmail messages
    for this company), **Notes** (editable).
  - Fields editable: status, next step, interview date, notes.
  - Screening decision + reason, gaps noted, which run processed it.

### 2.4 Runs
History of every pipeline run.
- List: date/time, live/dry, trigger (schedule / manual), duration, sources used, counts (fetched, new, dropped by
  rule/dedupe, screened, accepted, submitted, queued, skipped, errors), Composio calls used.
- Run detail:
  - Per-source breakdown (each ATS board / itjobs page / Composio search: postings found, after prefilter).
  - Accepted list with outcome per posting (links into Applications).
  - Skipped list with reasons, grouped and counted ("Requires 5+ years Go: 3").
  - Errors with the log excerpt / traceback (collapsible).
  - Full **log viewer** (search, level filter, follow live while running).
  - The morning report rendered.
- **Run now** sheet: live or dry run, limit, sources (checkboxes: ATS, itjobs, Indeed/Composio, discovery,
  spontaneous emails), discovery minutes, optional single URL. Live progress (current step + posting), **Stop**.
- Live-run safety: switching to live asks for confirmation.

### 2.5 Discovery
Results of the browser-agent discovery phase.
- Companies found (Porto/Braga region): name, city, website, what they do, source.
- Per company: postings found, IEFP internship flag, spontaneous route (CV email / form URL), status (not yet
  contacted / emailed / applied / no route).
- Filter: IEFP internships first, has email, has form, city.
- Actions: open site, queue spontaneous application, mark "don't contact".

### 2.6 Replies (Gmail)
- Messages classified: **Interview · Coding test/assessment · Rejection · Received/acknowledgement · Other**.
- Each linked to its application; open in Gmail (browser link).
- Interview: set interview date → shows on Today and in the application; optional add to Calendar.
- Counters: response rate, rejections, interviews.

### 2.7 Emails sent
Spontaneous applications sent by email: company, address, date, subject, attachment, language (PT/EN), reply
status. Drafts waiting for approval appear in To-do.

### 2.8 Companies
One row per company: applications count, last applied, statuses, stated application limit and how many slots
left (e.g. "ElevenLabs: 1 of 2 used in 90 days"), skip-company toggle, notes.

### 2.9 Stats
Applications per day/week (submitted vs queued), funnel (found → accepted → submitted → replied → interview),
by source, by type, response rate, average time the user takes to clear to-dos. Simple, calm charts.

### 2.10 Settings
- **Schedule**: on/off, time (launchd), run Ollama at login.
- **Searches**: Composio search terms and locations, hours old, sites (LinkedIn always excluded, not selectable),
  calls per night; itjobs cities; ATS company list (add/remove board).
- **Rules**: per-company limits, max emails per night, roles/seniority exclusions, locations.
- **Models**: screening model, writing model (pick from installed Ollama models), test button.
- **Profile**: view/edit standard answers (`savedAnswers`) and skills list; open master resume.
- **Integrations**: Composio key status (set / missing / invalid — never display the key), job API quota,
  Gmail account in use, Chrome extension install instructions + status.
- **Paths**: job-search folder location.

### 2.11 Menu bar extra
Icon with a badge = number of to-dos. Menu: next to-do (click opens it), "Start focus mode", last run summary,
"Run now…", "Open app". Morning macOS notification: "4 applications need you · 1 interview reply".

---

## 3. Data the app reads/writes (all under `job-search/`)

| Data | File | Notes |
|---|---|---|
| Applications | `tracker.xlsx` (sheet 1; columns: ID, Date added, Company, Role, Term, Location, Deadline, Status, Status updated, Next step, Interview date, Posting, Folder, Resume file, Gaps, Notes) | Pipeline will also export `pipeline/state/app-data.json` (same rows, JSON) so the app needn't parse xlsx. Writes from the app go through a small CLI (`tracker.py update`) to keep one writer. |
| Job folder | `Applications/<date> <Company> - <Role>/` | `job-posting.md`, `Marco_Barbosa_Resume_<Co>.pdf`, `*-page1.png`, `cover-letter.txt` + PDF, `changes.md`, `application-record.md`, `filled.png`, `confirmation.png`, `email-draft.txt` |
| Run results | `pipeline/state/results-<date>[-dryrun].jsonl` | One JSON per event: `counts`, `skipped`, `result` (company, role, url, status, reason, folder) |
| Logs | `pipeline/logs/<date>.log` | Plain text, `time LEVEL message` |
| Reports | `pipeline/reports/<date>[-dryrun].md` | Rendered morning report |
| Prefill plans | `pipeline/prefill/plans/<date>.json` | List of {url, job, reason, folder, fields[{selector,label,value,type}], files[{selector,label,path,kind}], checkboxes, notes} |
| Prefill server | `http://127.0.0.1:8765` | Serves plans + files to the Chrome extension; app shows status and can start it |
| Discovery | `pipeline/discover/out/<date>.jsonl`, `companies-<date>.json` | {company, website, postings[], spontaneous{type,target}, internship, source} |
| Gmail pass | `pipeline/state/gmail-<date>.json` | {date, labeled, messages[{id, from, subject, date, category, company}]} |
| Emails sent | `pipeline/state/emailed.json` | addresses + dates |
| Quota | `pipeline/state/composio_quota.json` | {tool: {remaining, date}} |
| Seen postings | `pipeline/state/seen.json` | dedupe memory |
| Config | `pipeline/rules.yaml`, `pipeline/companies.yaml`, `profile.json`, `pipeline/.env` (never show secrets) | |
| Run | `pipeline/.venv/bin/python pipeline/run_night.py [--live\|--dry-run] --limit N --sources a,b --discover-minutes M --only-url URL` | App launches this as a subprocess and streams stdout |

The app should watch these files (FSEvents) and refresh live.

---

## 4. Rules the UI must respect
- The app never submits an application and never interacts with CAPTCHAs; it only opens links.
- LinkedIn is never automated and can't be enabled.
- Confirm before: live run, sending an email, bulk status changes.
- Never display the Composio API key or other secrets.

## 5. Design direction (for the designer)
- Native macOS look: sidebar (Today, To-do, Applications, Runs, Discovery, Replies, Emails, Companies, Stats,
  Settings), toolbar search, inspector panel for details. Light and dark mode.
- Calm and focused: the To-do count is the hero; everything else is secondary.
- Status colours: Submitted green, Needs you orange, Ready blue, Skipped grey, Error red, Interview purple.
- Dense but readable tables; keyboard-first (↑↓ to move, ⏎ open, ⌘⏎ mark submitted, S skip, F focus mode).
- Small delightful touches: progress ring for today's to-dos, confetti-free, subtle animation when an item is
  cleared.
- Deliverables wanted from the designer: sidebar + Today, To-do + Focus mode, Applications table + detail
  inspector, Run detail with log, Run-now sheet, Settings, menu bar popover; light & dark.
