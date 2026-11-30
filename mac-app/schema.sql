-- Job Pipeline shared database: the single source of truth for the pipeline (Python) and the Mac app (SwiftUI).
-- File: job-search/pipeline/state/jobs.db   Opened by both with: PRAGMA journal_mode=WAL; PRAGMA busy_timeout=5000;
-- PRAGMA foreign_keys=ON. Timestamps are ISO-8601 UTC text ('2026-11-29T22:50:08Z'). JSON columns hold JSON text.
-- tracker.xlsx is now an EXPORT of `applications` (pipeline/jobsdb.py export-xlsx), regenerated after every run and
-- after app edits (the app calls the export CLI, debounced). Never write tracker.xlsx directly.

PRAGMA user_version = 1;

CREATE TABLE IF NOT EXISTS runs (
  id            TEXT PRIMARY KEY,               -- 'R20261129-225008'
  started_at    TEXT NOT NULL,
  ended_at      TEXT,
  mode          TEXT NOT NULL CHECK (mode IN ('live','dry')),
  trigger       TEXT NOT NULL CHECK (trigger IN ('schedule','manual','app')),
  sources       TEXT NOT NULL,                  -- 'ats,itjobs,composio'
  limit_n       INTEGER,
  discover_min  INTEGER DEFAULT 0,
  only_url      TEXT,
  status        TEXT NOT NULL CHECK (status IN ('running','succeeded','failed','stopped')),
  pid           INTEGER,
  progress      TEXT,                           -- JSON {step:'find|screen|tailor|apply|email|gmail|report', label, done, total, current}
  counts        TEXT,                           -- JSON {fetched,new,dropped:{reason:n},screened,accepted,submitted,queued,skipped,errors,emailed}
  sources_detail TEXT,                          -- JSON [{source:'ats', board:'Ashby/ElevenLabs', found:108, after_prefilter:8}, ...]
  composio_calls INTEGER DEFAULT 0,
  error         TEXT,                           -- fatal error text, if failed
  log_path      TEXT,                           -- pipeline/logs/<date>.log (shared per day; run lines between markers)
  report_path   TEXT                            -- pipeline/reports/<date>.md / .html
);

CREATE TABLE IF NOT EXISTS companies (
  name          TEXT PRIMARY KEY,               -- canonical display name
  website       TEXT,
  city          TEXT,
  ats           TEXT,                           -- greenhouse|lever|ashby|smartrecruiters|workable|other
  board_slug    TEXT,
  limit_count   INTEGER,                        -- stated or default application limit
  limit_days    INTEGER,
  limit_source  TEXT,                           -- 'stated on posting' | 'default'
  skip          INTEGER NOT NULL DEFAULT 0,     -- 1 = never apply
  notes         TEXT
);

CREATE TABLE IF NOT EXISTS applications (
  id            TEXT PRIMARY KEY,               -- tracker ID 'A0081'
  created_at    TEXT NOT NULL,
  updated_at    TEXT NOT NULL,                  -- any change
  status_updated_at TEXT NOT NULL,
  company       TEXT NOT NULL,
  role          TEXT NOT NULL,
  type          TEXT NOT NULL DEFAULT 'job' CHECK (type IN ('job','internship','iefp_internship','spontaneous')),
  term          TEXT,                           -- 'Full time', 'Internship', ...
  location      TEXT,
  city          TEXT,
  work_mode     TEXT CHECK (work_mode IN ('onsite','hybrid','remote') OR work_mode IS NULL),
  source        TEXT,                           -- ats|itjobs|composio|discover|spontaneous|manual
  board         TEXT,                           -- 'Greenhouse','Ashby','Indeed','itjobs.pt','Email',...
  status        TEXT NOT NULL CHECK (status IN (
                  'skipped','ready','needs_you','submitted','error',
                  'interview','assessment','rejected','offer','withdrawn')),
  -- needs_you sub-kind (drives To-do grouping):
  todo_kind     TEXT CHECK (todo_kind IN ('human_check','sign_in','question','email_approve','apply_by_hand','check_went_through') OR todo_kind IS NULL),
  todo_reason   TEXT,                           -- plain words: 'reCAPTCHA on the last page'
  snoozed_until TEXT,
  next_step     TEXT,
  interview_at  TEXT,
  deadline      TEXT,                           -- 'YYYY-MM-DD' or NULL
  posting_url   TEXT,
  apply_url     TEXT,                           -- the form URL the user should open
  folder        TEXT,                           -- relative to job-search/ ('Applications/2026-11-29 X - Y')
  resume_file   TEXT,                           -- file name inside folder
  letter_file   TEXT,
  gaps          TEXT,
  notes         TEXT,
  screen_decision TEXT CHECK (screen_decision IN ('accept','skip') OR screen_decision IS NULL),
  screen_reason TEXT,
  run_id        TEXT REFERENCES runs(id),       -- run that last processed it
  description   TEXT,                           -- posting text (markdown)
  FOREIGN KEY (company) REFERENCES companies(name) DEFERRABLE INITIALLY DEFERRED
);
CREATE INDEX IF NOT EXISTS ix_app_status ON applications(status, status_updated_at DESC);
CREATE INDEX IF NOT EXISTS ix_app_company ON applications(company);
CREATE UNIQUE INDEX IF NOT EXISTS ux_app_posting ON applications(posting_url) WHERE posting_url IS NOT NULL;

-- Timeline: everything that happened to an application (and run-level skips, with application_id NULL).
CREATE TABLE IF NOT EXISTS events (
  id            INTEGER PRIMARY KEY AUTOINCREMENT,
  at            TEXT NOT NULL,
  application_id TEXT REFERENCES applications(id) ON DELETE CASCADE,
  run_id        TEXT REFERENCES runs(id),
  kind          TEXT NOT NULL CHECK (kind IN ('found','screened','skipped','tailored','filled','submitted','queued',
                  'error','emailed','reply','status_change','note','interview','answer_saved','opened')),
  title         TEXT NOT NULL,                  -- 'Screened · accepted'
  detail        TEXT,                           -- one line
  data          TEXT,                           -- JSON extra (e.g. {source, board, reason, traceback})
  actor         TEXT NOT NULL DEFAULT 'pipeline' CHECK (actor IN ('pipeline','app','user'))
);
CREATE INDEX IF NOT EXISTS ix_events_app ON events(application_id, at);
CREATE INDEX IF NOT EXISTS ix_events_run ON events(run_id, at);

-- Unanswered / answered form questions (To-do "questions to answer").
CREATE TABLE IF NOT EXISTS questions (
  id            INTEGER PRIMARY KEY AUTOINCREMENT,
  application_id TEXT NOT NULL REFERENCES applications(id) ON DELETE CASCADE,
  label         TEXT NOT NULL,
  kind          TEXT NOT NULL CHECK (kind IN ('text','textarea','single','multi','yesno','number','date')),
  options       TEXT,                           -- JSON array of strings
  required      INTEGER NOT NULL DEFAULT 1,
  answer        TEXT,
  answered_at   TEXT,
  save_as_standard INTEGER NOT NULL DEFAULT 0   -- app sets 1 -> pipeline copies into profile.json savedAnswers
);

-- Pre-fill plans served to the Chrome extension (prefill/server.py reads from here).
CREATE TABLE IF NOT EXISTS prefill_plans (
  application_id TEXT PRIMARY KEY REFERENCES applications(id) ON DELETE CASCADE,
  url           TEXT NOT NULL,
  plan          TEXT NOT NULL,                  -- JSON {fields:[{selector,label,value,type}], files:[{selector,label,path,kind}], checkboxes:[...], notes}
  updated_at    TEXT NOT NULL,
  last_served_at TEXT                           -- set by prefill server when the extension fetches it
);

CREATE TABLE IF NOT EXISTS emails (
  id            INTEGER PRIMARY KEY AUTOINCREMENT,
  application_id TEXT REFERENCES applications(id) ON DELETE SET NULL,
  company       TEXT,
  to_addr       TEXT NOT NULL,
  subject       TEXT NOT NULL,
  language      TEXT CHECK (language IN ('pt','en')),
  body          TEXT NOT NULL,
  attachment    TEXT,                           -- file path relative to job-search/
  status        TEXT NOT NULL CHECK (status IN ('sent','failed','draft')),
  error         TEXT,
  sent_at       TEXT,
  gmail_id      TEXT
);
CREATE INDEX IF NOT EXISTS ix_emails_to ON emails(to_addr);

CREATE TABLE IF NOT EXISTS replies (
  gmail_id      TEXT PRIMARY KEY,
  thread_id     TEXT,
  application_id TEXT REFERENCES applications(id) ON DELETE SET NULL,
  company       TEXT,
  from_addr     TEXT,
  subject       TEXT,
  snippet       TEXT,
  received_at   TEXT NOT NULL,
  category      TEXT NOT NULL CHECK (category IN ('interview','assessment','rejection','received','other')),
  gmail_url     TEXT,
  seen          INTEGER NOT NULL DEFAULT 0      -- app sets 1 when shown/opened
);
CREATE INDEX IF NOT EXISTS ix_replies_received ON replies(received_at DESC);

CREATE TABLE IF NOT EXISTS discovery (
  id            INTEGER PRIMARY KEY AUTOINCREMENT,
  company       TEXT NOT NULL,
  city          TEXT,
  website       TEXT,
  summary       TEXT,                           -- what they do
  iefp          INTEGER NOT NULL DEFAULT 0,
  route_type    TEXT CHECK (route_type IN ('email','form','posting','none') OR route_type IS NULL),
  route_target  TEXT,
  postings      TEXT,                           -- JSON [{title,url}]
  status        TEXT NOT NULL DEFAULT 'new' CHECK (status IN ('new','emailed','applied','no_route','dont_contact')),
  source        TEXT,
  found_at      TEXT NOT NULL,
  run_id        TEXT REFERENCES runs(id),
  UNIQUE (company)
);

-- Small key/value health + status written by the pipeline and helpers; the app only reads (except 'app.*' keys).
-- Keys: 'ollama' {running, models:[...]}, 'composio.quota' {tool:{remaining,limit,resets_at}},
--       'prefill_server' {running, port, pid}, 'extension' {last_ping_at}, 'schedule' {enabled, time},
--       'last_run' {id,status}, 'gmail' {account, connected}
CREATE TABLE IF NOT EXISTS kv (
  key           TEXT PRIMARY KEY,
  value         TEXT NOT NULL,                  -- JSON
  updated_at    TEXT NOT NULL
);

-- Convenience view for the app's To-do list.
CREATE VIEW IF NOT EXISTS todo AS
  SELECT * FROM applications
  WHERE status IN ('needs_you','ready')
    AND (snoozed_until IS NULL OR snoozed_until <= strftime('%Y-%m-%dT%H:%M:%SZ','now'));
