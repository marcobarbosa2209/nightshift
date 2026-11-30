"""Fill plans for queued applications: prefill/plans/<date>.json (dry runs: <date>-dryrun.json)."""
import json

from common import PIPE, TODAY

PLANS = PIPE / "prefill" / "plans"


def plan_path(dry=False):
    PLANS.mkdir(parents=True, exist_ok=True)
    return PLANS / f"{TODAY}{'-dryrun' if dry else ''}.json"


def load(dry=False):
    p = plan_path(dry)
    return json.loads(p.read_text()) if p.exists() else []


def add_plan(plan, job, folder, reason, dry=False):
    plans = load(dry)
    plans = [x for x in plans if x["url"] != plan["url"]]
    plans.append({"url": plan["url"], "job": plan.get("job", ""), "reason": reason, "folder": str(folder),
                  "fields": plan.get("fields", []), "files": plan.get("files", []),
                  "checkboxes": plan.get("checkboxes", []), "notes": plan.get("notes", [])})
    plan_path(dry).write_text(json.dumps(plans, indent=1, ensure_ascii=False))
