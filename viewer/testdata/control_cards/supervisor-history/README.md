# control_cards sample: supervisor history

Golden sample for `scripts/gates/g_control_cards.py --supervisor` (CI golden mode):
three valid archives, names `<local date>T<time>.<receivedAtMs>.<promptId8>.json`
(suffix `p<ms>` as production prompt ids are `p<ms>-<pid>`), one per day. Git does not keep the 0600 mode; that and the SLO window are only
judged in `--slo` mode against a live directory.
