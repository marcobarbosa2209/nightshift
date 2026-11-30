import re

from apply.base import BaseApplier


class Ashby(BaseApplier):
    name = "ashby"
    apply_suffix = "/application"
    submit_texts = ["submit application", "submit"]
    combo_first_ok = False                 # Location: only pick an option that really matches what we typed

    def combo_candidates(self, f, vals):
        if re.search(r"^location|country|where.*(based|reside|located)|residing", f["label"], re.I):
            return [vals["country"], f"{vals['city']}, {vals['country']}", vals["city"]]
        return super().combo_candidates(f, vals)
