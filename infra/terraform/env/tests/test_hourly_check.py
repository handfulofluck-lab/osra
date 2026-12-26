"""The hourly check against stand-ins for AWS: no boto3, no account, no waiting."""

from datetime import datetime, timedelta, timezone
import importlib.util
import json
from pathlib import Path
import traceback
import unittest

SOURCE = Path(__file__).resolve().parents[1] / "functions" / "hourly_check.py"
spec = importlib.util.spec_from_file_location("hourly_check", SOURCE)
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)

NOW = datetime(2026, 12, 28, 10, 7, tzinfo=timezone.utc)
DAILY = datetime(2026, 12, 28, 5, 7, tzinfo=timezone.utc)
TARGET = {
    "name": "live server", "account_id": "000000000000", "region": "eu-central-1", "cluster": "c",
    "services": ["api"], "database": "db", "database_ok": ["available", "backing-up"], "database_free_percent": 10,
    "budgets": ["month"],
}


class Denied(Exception):
    response = {"Error": {"Code": "AccessDenied", "Message": "arn:aws:iam::000000000000:role/private-detail"}}


class Aws:
    """One server, healthy unless a test says otherwise."""

    def __init__(self, **wrong):
        self.desired, self.running, self.exists, self.health = 2, 2, True, ["healthy", "healthy"]
        self.rollout, self.rollout_age, self.free_gb, self.state = "COMPLETED", 5, 60, "available"
        self.spent, self.forecast, self.deny, self.points = 324, 389, set(), True
        self.__dict__.update(wrong)
        self.calls = []

    def __getattr__(self, name):
        raise AssertionError(f"the check called {name}, which is not on its list of reads")

    def _in(self, name):
        self.calls.append(name)
        if name in self.deny:
            raise Denied()

    def list_services(self, **_):
        self._in("list_services")
        return {"serviceArns": ["arn/api"] if self.exists else []}

    def describe_services(self, **_):
        self._in("describe_services")
        return {"failures": [], "services": [{
            "serviceName": "api", "status": "ACTIVE", "desiredCount": self.desired, "runningCount": self.running,
            "deployments": [{"rolloutState": self.rollout, "createdAt": NOW - timedelta(minutes=self.rollout_age)}],
            "loadBalancers": [{"targetGroupArn": "tg"}],
        }]}

    def describe_target_health(self, **_):
        self._in("describe_target_health")
        return {"TargetHealthDescriptions": [{"TargetHealth": {"State": s}} for s in self.health]}

    def describe_db_instances(self, **_):
        self._in("describe_db_instances")
        return {"DBInstances": [{"DBInstanceStatus": self.state, "AllocatedStorage": 100}]}

    def get_metric_statistics(self, **_):
        self._in("get_metric_statistics")
        return {"Datapoints": [
            {"Timestamp": NOW, "Minimum": self.free_gb * 1024**3},
            {"Timestamp": NOW - timedelta(minutes=30), "Minimum": 1.0},
        ] if self.points else []}

    def describe_budget(self, **_):
        self._in("describe_budget")
        return {"Budget": {"BudgetLimit": {"Amount": "500"}, "CalculatedSpend": {
            "ActualSpend": {"Amount": str(self.spent)}, "ForecastedSpend": {"Amount": str(self.forecast)}}}}


class Logs:
    def __init__(self, before=None, broken=False, unsettled=(), unclear=False):
        self.before, self.broken, self.unsettled, self.unclear = before, broken, list(unsettled), unclear

    def filter_log_events(self, **kwargs):
        if self.broken:
            raise Denied()
        if self.before is None:
            return {"events": []}
        if "nextToken" not in kwargs:
            return {"events": [{"timestamp": 1, "message": json.dumps({"hourly_check": "done", "problems": ["old"]})}], "nextToken": "n"}
        return {"events": [{"timestamp": 2, "message": json.dumps({"hourly_check": "done", "problems": self.before, "unsettled": self.unsettled, "unclear": self.unclear})}]}


class HourlyCheck(unittest.TestCase):
    def go(self, *looks, before=(), now=NOW, target=TARGET, broken_log=False, publish=None, unsettled=(), unclear=False):
        looks = list(looks) or [Aws()]
        mails, waits, lines = [], [], []
        used = iter(looks + [looks[-1]])
        result = check.run(
            [target], lambda _t: (lambda a: {k: a for k in ("ecs", "elbv2", "rds", "cloudwatch", "budgets")})(next(used)),
            Logs(None if before is None else list(before), broken_log, unsettled, unclear), "group", publish or (lambda *m: mails.append(m)),
            daily_hour=5, now=now, sleep=waits.append, emit=lines.append,
        )
        self.assertEqual(json.loads(lines[-1]), result)
        return result, mails, waits

    def test_all_well_is_silent(self):
        result, mails, waits = self.go()
        self.assertEqual((result["problems"], mails, waits), ([], [], []))

    def test_once_a_day_it_says_all_fine_with_the_numbers(self):
        _, mails, _ = self.go(now=DAILY)
        self.assertEqual(mails[0][0], "OSRA servers: all fine")
        for part in ("09:07 UAE time", "2 of 2 running", "60.0 of 100 GB free", "US$324 of US$500"):
            self.assertIn(part, mails[0][1])

    def test_each_kind_of_problem_is_mailed(self):
        for wrong, name in [
            ({"health": ["unhealthy"]}, "live server:answer:api"),
            ({"health": []}, "live server:answer:api"),
            ({"running": 0}, "live server:down:api"),
            ({"desired": 0, "running": 0}, "live server:off:api"),
            ({"exists": False}, "live server:gone:api"),
            ({"rollout": "FAILED"}, "live server:update:api"),
            ({"rollout": "IN_PROGRESS", "rollout_age": 61}, "live server:update:api"),
            ({"free_gb": 9.9}, "live server:database:room"),
            ({"state": "storage-full"}, "live server:database:state"),
            ({"points": False}, "live server:database:unread"),
            ({"spent": 501}, "live server:budget:month"),
            ({"forecast": 501}, "live server:forecast:month"),
        ]:
            with self.subTest(wrong=wrong):
                result, mails, waits = self.go(Aws(**wrong))
                self.assertIn(name, result["problems"])
                self.assertEqual(len(mails), 1)
                self.assertEqual(waits, [90])

    def test_a_normal_update_and_one_sick_copy_are_not_problems(self):
        result, mails, _ = self.go(Aws(rollout="IN_PROGRESS", rollout_age=59, health=["healthy", "unhealthy"]))
        self.assertEqual((result["problems"], mails), ([], []))

    def test_what_cannot_be_read_is_never_fine_and_the_rest_is_still_checked(self):
        for call, what in [("list_services", "the servers"), ("describe_target_health", "the servers"),
                           ("get_metric_statistics", "the database"), ("describe_budget", "the cost")]:
            with self.subTest(call=call):
                aws = Aws(deny={call})
                result, mails, _ = self.go(aws)
                self.assertEqual(result["problems"], [f"live server:unread:{what}"])
                self.assertIn("AccessDenied", mails[0][1])
                self.assertNotIn("private-detail", mails[0][1])
                self.assertIn("describe_budget", aws.calls)

    def test_a_server_whose_role_is_refused_is_a_problem(self):
        def refused(_target):
            raise Denied()
        problems, _ = check.look([TARGET], refused, NOW)
        self.assertEqual(list(problems), ["live server:unread:all"])

    def test_a_problem_gone_at_the_second_look_is_not_mailed(self):
        result, mails, waits = self.go(Aws(health=[]), Aws())
        self.assertEqual((result["problems"], mails, waits), ([], [], [90]))

    def test_the_same_problem_is_mailed_once_then_only_daily(self):
        same = ["live server:answer:api"]
        self.assertEqual(self.go(Aws(health=[]), before=same)[1], [])
        daily = self.go(Aws(health=[]), before=same, now=DAILY)[1]
        self.assertEqual(daily[0][0], "OSRA servers: 1 problem")

    def test_a_second_problem_and_the_end_of_a_problem_are_mailed(self):
        same = ["live server:answer:api"]
        self.assertEqual(self.go(Aws(health=[], free_gb=1), before=same)[1][0][0], "OSRA servers: 2 problems")
        self.assertEqual(self.go(before=same)[1][0][0], "OSRA servers: fine again")

    def test_without_the_last_run_a_problem_is_mailed(self):
        self.assertEqual(len(self.go(Aws(health=[]), before=None)[1]), 1)
        result, mails, _ = self.go(Aws(health=[]), broken_log=True)
        self.assertEqual((len(mails), result["last_run_unread"]), (1, "AccessDenied"))

    def test_a_failed_mail_is_an_error_and_leaves_no_done_line(self):
        def refuse(*_):
            raise Denied()
        with self.assertRaises(RuntimeError) as caught:
            self.go(Aws(health=[]), publish=refuse)
        # What the log would show: the kind of error, never the provider's own text.
        shown = "".join(traceback.format_exception(caught.exception))
        self.assertIn("the mail was not sent (AccessDenied)", shown)
        self.assertNotIn("private-detail", shown)
        self.assertIsNone(caught.exception.__context__)

    def test_a_server_that_fails_in_another_way_is_never_called_fine(self):
        same = ["live server:answer:api"]
        for second, open_now in [
            (Aws(deny={"list_services"}), same),
            (Aws(deny={"describe_target_health"}), same),
            (Aws(running=0, health=[]), ["live server:answer:api", "live server:down:api"]),
            (Aws(running=0), ["live server:down:api"]),
            (Aws(exists=False), ["live server:gone:api"]),
        ]:
            for now in (NOW, DAILY):
                with self.subTest(second=second.__dict__, now=now):
                    result, mails, _ = self.go(Aws(health=[]), second, before=same, now=now)
                    self.assertEqual(result["problems"], open_now)
                    self.assertFalse([m for m in mails if "fine" in m[0]], mails)
        self.assertEqual(self.go(Aws(health=[]), Aws(), before=same)[1][0][0], "OSRA servers: fine again")

    def test_an_open_problem_stays_open_while_nothing_can_be_read(self):
        same = ["live server:answer:api", "live server:database:room"]
        everything = {"list_services", "describe_db_instances", "describe_budget"}
        result, mails, _ = self.go(Aws(deny=everything), before=same)
        self.assertEqual(result["problems"], sorted(same + [f"live server:unread:the {w}" for w in ("cost", "database", "servers")]))
        self.assertEqual(mails[0][0], "OSRA servers: 5 problems")

    def test_one_problem_can_end_while_another_begins(self):
        result, mails, _ = self.go(Aws(free_gb=1), before=["live server:answer:api"])
        self.assertEqual((result["problems"], mails[0][0]), (["live server:database:room"], "OSRA servers: 1 problem"))

    def test_seen_only_in_the_last_look_is_written_down_and_counts_when_it_happens_again(self):
        looks = (Aws(free_gb=1), Aws(deny={"list_services"}))
        name = "live server:unread:the servers"
        result, mails, _ = self.go(*looks)
        self.assertEqual((result["problems"], result["unsettled"], mails), ([], [name], []))
        self.assertEqual(self.go(*looks, now=DAILY)[1][0][0], "OSRA servers: one check is not settled")
        result, mails, _ = self.go(*looks, unsettled=[name])
        self.assertEqual((result["problems"], mails[0][0]), ([name], "OSRA servers: 1 problem"))
        self.assertEqual(self.go(*looks, before=None)[0]["problems"], [name])

    def test_not_settled_somewhere_else_does_not_count_here(self):
        looks = (Aws(free_gb=1), Aws(deny={"list_services"}))
        for elsewhere in ("test server:unread:the cost", "test server:unread:the servers", "live server:unread:the cost"):
            result, mails, _ = self.go(*looks, unsettled=[elsewhere])
            self.assertEqual((result["problems"], result["unsettled"]), ([], ["live server:unread:the servers"]))
            # The warning about two unclear hours is a mail of its own, and calls nothing a problem.
            self.assertEqual([m[0] for m in mails], ["OSRA servers: the checks have been unclear for two hours"])
            self.assertIn("Seen once, not confirmed: live server: the servers could not be read (AccessDenied).", mails[0][1])
            self.assertTrue(result["unclear"])
            self.assertEqual(self.go(*looks, unsettled=[elsewhere], unclear=True)[1], [])
        for here in ("live server:unread:all", "live server:down:api"):
            self.assertEqual(self.go(*looks, unsettled=[here])[0]["problems"], ["live server:unread:the servers"])

    def test_healthy_now_with_an_unreadable_last_run_is_silent_and_says_so(self):
        result, mails, _ = self.go(broken_log=True)
        self.assertEqual((result["problems"], mails, result["last_run_unread"]), ([], [], "AccessDenied"))

    def test_before_the_server_is_switched_on_nothing_is_missing(self):
        result, mails, _ = self.go(Aws(exists=False), target={**TARGET, "services": []}, now=DAILY)
        self.assertEqual(result["problems"], [])
        self.assertIn("no server yet, as planned", mails[0][1])


if __name__ == "__main__":
    unittest.main()
