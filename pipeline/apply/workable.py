from apply.base import BaseApplier


class Workable(BaseApplier):
    name = "workable"
    open_texts = ["apply for this job", "apply now", "apply"]
    submit_texts = ["submit application", "submit"]

    def target_url(self, url):
        if "apply.workable.com" in url and "/apply" not in url:
            return url.rstrip("/") + "/apply/"
        return url
