#!/usr/bin/env python3
"""Builds Fixtures/sample.db (from ../../schema.sql) and Fixtures/root/ (fake job-search folder) with fully synthetic sample data.
Usage: python3 make_fixture.py   (timestamps are relative to now). Nothing is copied from a real job search.
Optional: FIXTURE_PDF=/path/to/any.pdf is copied in as the sample resume/letter so the PDF preview has something to show."""
import sqlite3, os, json, shutil, datetime as dt, pathlib
here = pathlib.Path(__file__).parent
schema = (here.parent.parent / "schema.sql").read_text()
db_path = here / "sample.db"
root = here / "root"
for p in (db_path, pathlib.Path(str(db_path) + "-wal"), pathlib.Path(str(db_path) + "-shm")):
    if p.exists(): p.unlink()
if root.exists(): shutil.rmtree(root)
(root / "pipeline/logs").mkdir(parents=True); (root / "pipeline/state").mkdir(parents=True); (root / "pipeline/reports").mkdir(parents=True)
repo = here.parent.parent.parent       # repo root (contains pipeline/ and mac-app/)
now = dt.datetime.now(dt.timezone.utc).replace(microsecond=0)
def iso(d): return d.strftime("%Y-%m-%dT%H:%M:%SZ")
def ago(**k): return iso(now - dt.timedelta(**k))
today = dt.datetime.now().strftime("%Y-%m-%d")
(root / f"pipeline/logs/{today}.log").write_text("01:00:02 INFO run started (synthetic fixture)\n01:47:10 INFO run finished\n")
for src, dst in (("pipeline/rules.example.yaml", "pipeline/rules.yaml"), ("pipeline/companies.example.yaml", "pipeline/companies.yaml"),
                 ("pipeline/profile.example.json", "profile.json"), ("pipeline/com.marco.jobpipeline.plist", "pipeline/com.marco.jobpipeline.plist")):
    shutil.copy(repo / src, root / dst)
pdf = pathlib.Path(os.environ.get("FIXTURE_PDF", "/nonexistent.pdf"))

con = sqlite3.connect(db_path)
con.execute("PRAGMA journal_mode=WAL")
con.executescript(schema)

# ---- runs
def run(i, started, minutes, mode, trig, status, counts, srcs="ats,itjobs,composio,emails", err=None, calls=3, progress=None):
    ended = None if status == "running" else iso(started + dt.timedelta(minutes=minutes))
    rid = "R" + started.strftime("%Y%m%d-%H%M%S")
    con.execute("INSERT INTO runs VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
      (rid, iso(started), ended, mode, trig, srcs, 40, 0, None, status, None, json.dumps(progress) if progress else None,
       json.dumps(counts) if counts else None, json.dumps(SOURCES) if i == 0 else None, calls, err, f"pipeline/logs/{started.strftime('%Y-%m-%d')}.log",
       f"pipeline/reports/{started.strftime('%Y-%m-%d')}.md"))
    return rid
SOURCES = [
 {"source":"ats","board":"Greenhouse · 9 boards","found":61,"after_prefilter":9},{"source":"ats","board":"Lever · 4 boards","found":22,"after_prefilter":4},
 {"source":"ats","board":"Ashby · 5 boards","found":18,"after_prefilter":5},{"source":"ats","board":"SmartRecruiters · 3 boards","found":14,"after_prefilter":2},
 {"source":"ats","board":"Workable · 2 boards","found":9,"after_prefilter":1},{"source":"itjobs","board":"itjobs.pt Porto","found":41,"after_prefilter":8},
 {"source":"itjobs","board":"itjobs.pt Braga","found":17,"after_prefilter":3},{"source":"composio","board":"Indeed via Composio · 1 call","found":24,"after_prefilter":4},
 {"source":"composio","board":"Glassdoor via Composio · 1 call","found":6,"after_prefilter":1},{"source":"composio","board":"Google Jobs via Composio · 1 call","found":2,"after_prefilter":1}]
c0 = {"fetched":214,"new":38,"dropped":{"Seen before":120,"Company limit":30,"Not a software role":26},"screened":38,"accepted":14,"submitted":6,"queued":7,"skipped":24,"errors":1,"emailed":2}
d = now.replace(hour=1, minute=0, second=0) if now.hour >= 1 else (now - dt.timedelta(days=1)).replace(hour=1, minute=0, second=0)
r_last = run(0, d, 47, "live", "schedule", "succeeded", c0)
r_dry = run(1, d - dt.timedelta(hours=6, minutes=48), 6, "dry", "manual", "succeeded", {"fetched":60,"new":9,"screened":9,"accepted":5,"submitted":0,"queued":2,"skipped":4,"errors":0}, calls=1)
for k, (mins, st, cnt, err) in enumerate([(52,"succeeded",{"fetched":190,"new":30,"screened":30,"accepted":11,"submitted":5,"queued":6,"skipped":19,"errors":0},None),
    (44,"succeeded",{"fetched":201,"new":27,"screened":27,"accepted":9,"submitted":4,"queued":5,"skipped":18,"errors":0},None),
    (1,"failed",None,"Ollama was not running"),(39,"succeeded",{"fetched":150,"new":22,"screened":22,"accepted":9,"submitted":6,"queued":3,"skipped":13,"errors":0},None),
    (41,"succeeded",{"fetched":160,"new":25,"screened":25,"accepted":7,"submitted":3,"queued":4,"skipped":18,"errors":0},None)]):
    run(k+2, d - dt.timedelta(days=k+1), mins, "live", "schedule", st, cnt, err=err)

# ---- companies / applications
A = [  # id, created_days_ago, company, role, type, city, mode, status, todo_kind, reason, source, board, deadline, next_step, interview, loc, age_h
 ("A0112","Talkdesk","Full Stack Engineer","job","Porto","hybrid","needs_you","human_check","reCAPTCHA on the last page","ats","Greenhouse",None,"Solve reCAPTCHA",None,7),
 ("A0111","Mindera","Mobile Developer (Flutter)","job","Porto","remote","needs_you","question","1 required question has no saved answer","ats","Ashby","2026-12-06","Answer 1 question",None,7),
 ("A0110","Uphold","Junior Backend Engineer","job","Braga","hybrid","submitted",None,None,"ats","Lever",None,"Wait for a reply",None,6),
 ("A0109","Checkmarx","Software Engineer (Full Stack)","job","Braga","hybrid","submitted",None,None,"ats","Greenhouse",None,"Wait for a reply",None,6),
 ("A0108","Sonae MC","Frontend Developer","job","Maia","hybrid","ready",None,"Review and submit","ats","SmartRecruiters","2026-12-03","Review and submit",None,6),
 ("A0107","Continental","Software Developer (Python)","job","Porto","onsite","error",None,"Form page never finished loading","ats","Workable",None,"Retry or apply by hand",None,6),
 ("A0106","Lumora Software","Spontaneous application · IEFP internship","iefp_internship","Braga","onsite","needs_you","email_approve","Email ready to approve (PT)","discover","Email",None,"Approve the email",None,7),
 ("A0113","Feedzai","Software Engineer, Frontend","job","Porto","hybrid","needs_you","human_check","Cloudflare Turnstile before submit","ats","Greenhouse","2026-12-04","Solve Turnstile",None,7),
 ("A0114","Blip","Flutter Developer","job","Porto","onsite","needs_you","human_check","hCaptcha on page 2","ats","SmartRecruiters",None,"Solve hCaptcha",None,26),
 ("A0115","OutSystems","Software Engineer","job","Braga","hybrid","needs_you","human_check","Bot protection (DataDome)","ats","Lever",None,"Open it yourself",None,27),
 ("A0116","Critical TechWorks","Full Stack Developer","job","Porto","hybrid","needs_you","sign_in","Account required (SuccessFactors)","itjobs","itjobs.pt",None,"Sign in to apply",None,7),
 ("A0071","Natixis in Portugal","Junior Java Developer","job","Porto","hybrid","needs_you","sign_in","Sign-in required (Workday)","itjobs","itjobs.pt","2026-12-01","Sign in to apply",None,50),
 ("A0117","Infraspeak","Software Engineer","job","Porto","hybrid","needs_you","question","2 required questions have no saved answer","ats","Ashby",None,"Answer 2 questions",None,7),
 ("A0118","Norteware","Spontaneous application","spontaneous","Porto","hybrid","needs_you","email_approve","Email ready to approve (EN)","discover","Email",None,"Approve the email",None,7),
 ("A0119","Glintt","Frontend Developer","job","Porto","onsite","needs_you","apply_by_hand","Indeed Easy Apply only","composio","Indeed",None,"Apply on Indeed",None,28),
 ("A0120","Jumia","Backend Engineer","job","Porto","hybrid","needs_you","check_went_through","Clicked submit, no confirmation seen","ats","Workable",None,"Check it went through",None,7),
 ("A0104","Euronext Technology Center","Junior Developer","job","Porto","hybrid","assessment",None,None,"ats","SmartRecruiters","2026-12-06","Send the take-home",None,24*14),
 ("A0101","Farfetch","Frontend Engineer","job","Porto","hybrid","rejected",None,None,"ats","Greenhouse",None,None,None,30),
 ("A0098","Farfetch","Senior Backend Engineer (Go)","job","Porto","hybrid","skipped",None,None,"ats","Greenhouse",None,None,None,30),
 ("A0087","Sword Health","Backend Engineer (Node.js)","job","Porto","hybrid","interview",None,None,"ats","Greenhouse",None,"Prepare the technical interview","+4d",48),
 ("A0079","Primavera BSS","Estágio IEFP · Desenvolvimento","iefp_internship","Braga","onsite","submitted",None,None,"discover","Email",None,"Wait for a reply",None,24*11),
 ("A0064","Bosch Car Multimedia","Software Developer Intern","internship","Braga","onsite","submitted",None,None,"ats","SmartRecruiters",None,"Wait for a reply",None,24*17),
 ("A0090","Supabase","Developer Success Engineer","job","Remote","remote","submitted",None,None,"ats","Ashby",None,"Wait for a reply",None,24*9),
 ("A0091","ElevenLabs","Software Engineer, Product","job","Remote","remote","submitted",None,None,"ats","Ashby",None,"Wait for a reply",None,24*8),
 ("A0092","GoCardless","Backend Engineer","job","Remote","remote","skipped",None,None,"ats","Greenhouse",None,None,None,24*8),
 ("A0093","Resend","Frontend Engineer","job","Remote","remote","skipped",None,None,"ats","Ashby",None,None,None,24*7),
 ("A0094","Wayflyer","QA Engineer","job","Remote","remote","withdrawn",None,None,"ats","Ashby",None,None,None,24*7),
 ("A0095","ClickHouse","Software Engineer","job","Remote","remote","submitted",None,None,"ats","Ashby",None,"Wait for a reply",None,24*6),
]
companies = {a[1]: a for a in A}  # a[1] is the company (a[2] is the role)
LIM = {"ElevenLabs": (2, 90, "stated on posting")}
for name in companies:
    lc, ld, ls = LIM.get(name, (2, 30, "default"))
    con.execute("INSERT INTO companies(name,website,city,limit_count,limit_days,limit_source) VALUES (?,?,?,?,?,?)",
        (name, f"https://www.{name.lower().replace(' ','')}.com", companies[name][4], lc, ld, ls))
con.execute("UPDATE companies SET notes='Great culture notes from friend' WHERE name='Mindera'")
folders = {}
for i, a in enumerate(A):
    (aid, co, role, typ, city, mode, st, tk, reason, src, board, dl, nxt, iv, age) = a
    t = now - dt.timedelta(hours=age)
    folder = f"Applications/{t.strftime('%Y-%m-%d')} {co} - {role[:24]}"
    fabs = root / folder; fabs.mkdir(parents=True, exist_ok=True)
    resume = f"Alex_Example_Resume_{co.split()[0]}.pdf"
    if pdf.exists() and i < 12:
        shutil.copy(pdf, fabs / resume); shutil.copy(pdf, fabs / "cover-letter.pdf")
    (fabs / "job-posting.md").write_text(f"# {role}\n\n{co} · {city}\n\n## About the role\nWork with a small product team building customer-facing software. You will own features end to end.\n\n## Requirements\n- 1-3 years with TypeScript, React or Node.js\n- Comfortable with SQL and REST APIs\n- English; Portuguese is a plus\n\n## Nice to have\n- Flutter, Docker\n")
    interview = iso(now + dt.timedelta(days=4)) if iv else None
    con.execute("""INSERT INTO applications(id,created_at,updated_at,status_updated_at,company,role,type,term,location,city,work_mode,source,board,status,todo_kind,todo_reason,next_step,interview_at,deadline,posting_url,apply_url,folder,resume_file,letter_file,gaps,notes,screen_decision,screen_reason,run_id,description)
      VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)""",
      (aid, iso(t - dt.timedelta(hours=1)), iso(t), iso(t), co, role, typ, "Internship" if "intern" in typ else "Full time", f"{city}, Portugal", city, mode, src, board, st, tk, reason, nxt, interview, dl,
       f"https://boards.example.com/{co.lower().replace(' ','')}/jobs/{aid}", f"https://boards.example.com/{co.lower().replace(' ','')}/jobs/{aid}/apply", folder, resume if i < 12 else None,
       "cover-letter.pdf" if i < 12 else None, "No production Kubernetes" if aid == "A0087" else None, None,
       "accept" if st != "skipped" else "skip", "Node.js and TypeScript backend, 1–3 years, hybrid in Porto" if st != "skipped" else "Asks for 5+ years of experience",
       r_last if age < 24 else r_dry, (root / folder / "job-posting.md").read_text()))
    ev = [("found", "Found", f"Posting on {board}", t - dt.timedelta(minutes=70)), ("screened", "Screened · accepted" if st != "skipped" else "Screened · skipped", "Node.js and TypeScript backend, 1–3 years, hybrid in Porto", t - dt.timedelta(minutes=60))]
    if st != "skipped":
        ev += [("tailored", "Tailored", "One-page resume and cover letter", t - dt.timedelta(minutes=45)), ("filled", "Filled", "3 pages · 14 fields · 2 files", t - dt.timedelta(minutes=30))]
        if st in ("submitted","interview","assessment","rejected"): ev.append(("submitted", "Submitted", "Confirmation page seen", t - dt.timedelta(minutes=20)))
        if st == "needs_you": ev.append(("queued", "Queued for you", reason, t - dt.timedelta(minutes=20)))
        if st == "interview": ev += [("reply","Reply · interview","Invitation to a technical interview", t),("interview","Interview","10:00 · added to Calendar", t)]
    for k, ti, de, at in ev:
        con.execute("INSERT INTO events(at,application_id,run_id,kind,title,detail) VALUES (?,?,?,?,?,?)", (iso(at), aid, r_last, k, ti, de))
    if tk in ("human_check","sign_in","apply_by_hand","check_went_through","question") :
        plan = {"fields":[{"selector":"#first_name","label":"First name","value":"Alex","type":"text"},{"selector":"#email","label":"Email","value":"alex.example@example.com","type":"text"},
                          {"selector":"#why","label":f"Why do you want to join {co}?","value":"I build customer-facing products end to end, from React front ends to Supabase back ends.","type":"textarea"},
                          {"selector":"#notice","label":"Notice period","value":"30 days","type":"text"}],
                "files":[{"selector":"#resume","label":"Resume","path":f"{folder}/{resume}","kind":"resume"}],"checkboxes":[],"notes":""}
        con.execute("INSERT INTO prefill_plans VALUES (?,?,?,?,?)", (aid, f"https://boards.example.com/{co.lower().replace(' ','')}/jobs/{aid}/apply", json.dumps(plan), iso(t), None))
con.execute("UPDATE applications SET notes='Recruiter: Ana (talent team). Technical interview with the backend lead.' WHERE id='A0087'")

# questions
Q = [("A0111","How many years of professional experience do you have with Flutter?","single",["Less than 1 year","1–2 years","3–5 years","More than 5 years"]),
     ("A0117","Expected gross annual salary (EUR)","text",None),("A0117","Notice period","single",["Immediately","15 days","30 days","60 days"])]
for aid,l,k,o in Q:
    con.execute("INSERT INTO questions(application_id,label,kind,options,required) VALUES (?,?,?,?,1)", (aid,l,k,json.dumps(o) if o else None))

# emails
mail_body_pt = "Olá,\n\nChamo-me Alex Example e gostava de me candidatar a um estágio IEFP na Lumora Software. Tenho cerca de três anos de experiência em desenvolvimento web e mobile (React, TypeScript, Flutter, Supabase).\n\nEm anexo envio o meu CV.\n\nCom os melhores cumprimentos,\nAlex Example"
mail_body_en = "Hi,\n\nI'm Alex Example, a full stack developer from Porto with about three years of experience in React, TypeScript, Flutter and Supabase. I'd love to join Norteware and have attached my resume.\n\nBest regards,\nAlex Example"
E = [("A0106","Lumora Software","candidaturas@lumora.pt","Candidatura espontânea — Estágio IEFP em desenvolvimento","pt",mail_body_pt,"draft",None),
     ("A0118","Norteware","jobs@norteware.pt","Spontaneous application — Full Stack Developer","en",mail_body_en,"draft",None),
     ("A0079","Primavera BSS","rh@primaverabss.com","Candidatura espontânea — Estágio IEFP","pt",mail_body_pt,"sent",ago(days=11)),
     (None,"Bosch Car Multimedia","careers@bosch.pt","Spontaneous application — Software Intern","en",mail_body_en,"sent",ago(days=12)),
     (None,"Blip","jobs@blip.pt","Candidatura espontânea","pt",mail_body_pt,"failed",ago(days=3))]
for aid,co,to,sub,lang,body,st,sent in E:
    con.execute("INSERT INTO emails(application_id,company,to_addr,subject,language,body,attachment,status,error,sent_at) VALUES (?,?,?,?,?,?,?,?,?,?)",
      (aid,co,to,sub,lang,body,f"Applications/x/Alex_Example_Resume_{co.split()[0]}.pdf",st,"Mailbox unavailable" if st=="failed" else None,sent))

# replies
R = [("g1","A0087","Sword Health","talent@swordhealth.com","Next steps: technical interview","Technical interview invitation · Thu 3 Dec, 10:00",ago(days=2),"interview",0),
     ("g2","A0104","Euronext Technology Center","careers@euronext.com","Your take-home assignment","Take-home assignment · due Sun 6 Dec",ago(days=1),"assessment",0),
     ("g3","A0101","Farfetch","no-reply@farfetch.com","Your application","They are going ahead with other candidates",ago(days=1,hours=2),"rejection",0),
     ("g4","A0109","Checkmarx","jobs@checkmarx.com","We received your application","Application received",ago(hours=5),"received",0),
     ("g5","A0095","ClickHouse","jobs@clickhouse.com","Thanks for applying","Application received",ago(days=5),"received",1)]
for g,aid,co,fr,sub,sn,at,cat,seen in R:
    con.execute("INSERT INTO replies VALUES (?,?,?,?,?,?,?,?,?,?,?)",(g,"t"+g,aid,co,fr,sub,sn,at,cat,f"https://mail.google.com/mail/u/0/#inbox/{g}",seen))

# discovery
D = [("Lumora Software","Braga","Software studio building apps for logistics",1,"email","candidaturas@lumora.pt","emailed"),
     ("Norteware","Porto","Consulting and product engineering",0,"email","jobs@norteware.pt","new"),
     ("Wipro Porto","Porto","IT services",0,"form","https://wipro.example/careers","new"),
     ("Bitmaker","Braga","Embedded and web",1,"form","https://bitmaker.example/join","new"),
     ("Seegno","Braga","Product design and development",0,"posting","https://seegno.example/jobs/1","new"),
     ("Eurotux","Braga","Open-source infrastructure",1,"email","rh@eurotux.example","new"),
     ("Ubiwhere","Porto","Smart city solutions",0,"none",None,"no_route"),
     ("Exictos","Porto","Digital products agency",0,"email","jobs@exictos.example","dont_contact")]
for c,city,summ,ief,rt,tgt,st in D:
    con.execute("INSERT INTO discovery(company,city,website,summary,iefp,route_type,route_target,postings,status,source,found_at,run_id) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)",
      (c,city,f"https://{c.lower().replace(' ','')}.example",summ,ief,rt,tgt,json.dumps([{"title":"Junior Developer","url":"https://x.example/1"}]) if rt=="posting" else "[]",st,"browser agent",ago(days=1),r_last))

# kv
kv = {"ollama":{"running":True,"models":["qwen2.5:7b","qwen2.5:14b"]},
      "composio.quota":{"JOB_SEARCH_JOBS_SEARCH_API_SEARCH_JOBS":{"remaining":19,"limit":100,"resets_at":"2026-12-01"}},
      "prefill_server":{"running":True,"port":8765,"pid":4242},"extension":{"last_ping_at":ago(minutes=3)},
      "schedule":{"enabled":True,"time":"01:00"},"last_run":{"id":r_last,"status":"succeeded"},"gmail":{"account":"alex.example@example.com","connected":True},
      "env":{"COMPOSIO_API_KEY":True}}
for k,v in kv.items(): con.execute("INSERT INTO kv VALUES (?,?,?)",(k,json.dumps(v),iso(now)))
con.commit(); con.execute("PRAGMA wal_checkpoint(TRUNCATE)"); con.close()
print("fixture ready:", db_path, "root:", root)
