from apply.base import BaseApplier


class SmartRecruiters(BaseApplier):
    """SmartRecruiters often shows an "I'm interested" button first; the base prepare() clicks it."""
    name = "smartrecruiters"
    open_texts = ["i'm interested", "i am interested", "apply now", "apply"]
    submit_texts = ["submit application", "submit", "send application"]
