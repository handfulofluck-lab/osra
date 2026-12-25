"""Hourly read-only check of OSRA's servers (osra#637, Karim's card of 25 Dec 2026).

It only reads, and sends one kind of thing: a mail through an SNS topic.

- Every hour: does each server answer, does its database have room, did an update fail, is the month's cost
  above its budget. A problem has to be there twice, 90 seconds apart, before it counts.
- A mail goes out when the list of problems changes (new, different or gone). A problem that stays is not
  mailed again every hour; the daily mail repeats it.
- Once a day: one mail, "all fine" or the open problems, with the numbers behind it.
- What cannot be read is a problem of its own. It never counts as fine.
- "Fine again" needs a last look that found nothing wrong there. A server that fails in a new way, or can no longer
  be read, stays an open problem. A problem seen only in the last look is "not settled": it is written down, and
  counts as a problem if the next hour is not settled at the same place either.
- If two hours in a row are not settled at different places, one mail of its own says that the checks are unclear.
  It names each finding as seen once, and none of them counts as a problem.

What the last run saw comes from this function's own log, so the function needs no right to write anywhere.
"""

import json
import os
import time
from datetime import datetime, timedelta, timezone

UAE = timezone(timedelta(hours=4))
SECOND_LOOK_SECONDS = 90
STUCK_UPDATE_MINUTES = 60
LOOK_BACK_HOURS = 3


def _name(exc):
    """The kind of error only. Provider texts can carry account numbers and names."""
    code = getattr(exc, "response", {}).get("Error", {}).get("Code")
    return code or type(exc).__name__


def check_services(target, clients, now):
    """Answers and updates. Returns (problems, facts)."""
    problems, facts = {}, []
    ecs, elb, name = clients["ecs"], clients["elbv2"], target["name"]

    arns, token = [], None
    while True:
        page = ecs.list_services(cluster=target["cluster"], **({"nextToken": token} if token else {}))
        arns += page["serviceArns"]
        token = page.get("nextToken")
        if not token:
            break
    services = []
    for start in range(0, len(arns), 10):
        reply = ecs.describe_services(cluster=target["cluster"], services=arns[start:start + 10])
        if reply.get("failures"):
            raise LookupError("a service could not be read")
        services += [s for s in reply["services"] if s["status"] == "ACTIVE"]

    seen = {s["serviceName"] for s in services}
    for wanted in target["services"]:
        if wanted not in seen:
            problems[f"{name}:gone:{wanted}"] = f"{name}: the service {wanted} does not exist, but it should be running."

    for s in sorted(services, key=lambda x: x["serviceName"]):
        label, desired, running = s["serviceName"], s["desiredCount"], s["runningCount"]
        if desired == 0:
            facts.append(f"{label}: switched off")
            if label in target["services"]:
                problems[f"{name}:off:{label}"] = f"{name}: {label} is switched off (0 copies wanted), but it should be running."
            continue
        facts.append(f"{label}: {running} of {desired} running")
        if running == 0:
            problems[f"{name}:down:{label}"] = f"{name}: {label} has no running copy ({desired} wanted)."
        for d in s.get("deployments", []):
            if d.get("rolloutState") == "FAILED":
                problems[f"{name}:update:{label}"] = f"{name}: the last update of {label} failed."
            elif d.get("rolloutState") == "IN_PROGRESS" and now - d["createdAt"] > timedelta(minutes=STUCK_UPDATE_MINUTES):
                problems[f"{name}:update:{label}"] = f"{name}: an update of {label} has been running for more than an hour."
        for lb in s.get("loadBalancers", []):
            health = elb.describe_target_health(TargetGroupArn=lb["targetGroupArn"])["TargetHealthDescriptions"]
            good = sum(1 for t in health if t["TargetHealth"]["State"] == "healthy")
            if good == 0:
                problems[f"{name}:answer:{label}"] = f"{name}: {label} does not answer its health check."
    if not services and not target["services"]:
        facts.append("no server yet, as planned")
    return problems, facts


def check_database(target, clients, now):
    problems, name = {}, target["name"]
    db = clients["rds"].describe_db_instances(DBInstanceIdentifier=target["database"])["DBInstances"][0]
    points = clients["cloudwatch"].get_metric_statistics(
        Namespace="AWS/RDS", MetricName="FreeStorageSpace",
        Dimensions=[{"Name": "DBInstanceIdentifier", "Value": target["database"]}],
        StartTime=now - timedelta(hours=1), EndTime=now, Period=300, Statistics=["Minimum"],
    )["Datapoints"]
    if db["DBInstanceStatus"] not in target["database_ok"]:
        problems[f"{name}:database:state"] = f"{name}: the database is \"{db['DBInstanceStatus']}\", not available."
    if not points:
        problems[f"{name}:database:unread"] = f"{name}: the database's free space could not be read."
        return problems, []
    free = max(points, key=lambda p: p["Timestamp"])["Minimum"] / 1024**3
    share = 100 * free / db["AllocatedStorage"]
    if share < target["database_free_percent"]:
        problems[f"{name}:database:room"] = f"{name}: the database has little room left ({free:.1f} GB of {db['AllocatedStorage']} GB)."
    return problems, [f"database: {free:.1f} of {db['AllocatedStorage']} GB free"]


def check_budgets(target, clients, _now):
    problems, facts, name = {}, [], target["name"]
    for wanted in target["budgets"]:
        b = clients["budgets"].describe_budget(AccountId=target["account_id"], BudgetName=wanted)["Budget"]
        limit = float(b["BudgetLimit"]["Amount"])
        spent = float(b["CalculatedSpend"]["ActualSpend"]["Amount"])
        forecast = b["CalculatedSpend"].get("ForecastedSpend")
        forecast = float(forecast["Amount"]) if forecast else None
        facts.append(f"cost this month: US${spent:.0f} of US${limit:.0f}" + (f", expected US${forecast:.0f}" if forecast else ""))
        if spent > limit:
            problems[f"{name}:budget:{wanted}"] = f"{name}: this month's cost is above the budget (US${spent:.0f} of US${limit:.0f})."
        elif forecast is not None and forecast > limit:
            problems[f"{name}:forecast:{wanted}"] = f"{name}: this month's cost is expected to pass the budget (US${forecast:.0f} of US${limit:.0f})."
    return problems, facts


CHECKS = [("the servers", check_services), ("the database", check_database), ("the cost", check_budgets)]


def look(targets, clients_for, now):
    problems, facts = {}, {}
    for target in targets:
        name = target["name"]
        facts[name] = []
        try:
            clients = clients_for(target)
        except Exception as exc:  # noqa: BLE001 - anything unread must be told, whatever its kind
            problems[f"{name}:unread:all"] = f"{name}: nothing could be read ({_name(exc)})."
            continue
        for what, check in CHECKS:
            try:
                found, seen = check(target, clients, now)
            except Exception as exc:  # noqa: BLE001
                problems[f"{name}:unread:{what}"] = f"{name}: {what} could not be read ({_name(exc)})."
                continue
            problems.update(found)
            facts[name] += seen
    return problems, facts


def last_run(logs, group, now):
    """What the newest earlier run wrote down, or None when there is none to read."""
    newest, token = None, None
    start = int((now - timedelta(hours=LOOK_BACK_HOURS)).timestamp() * 1000)
    while True:
        page = logs.filter_log_events(
            logGroupName=group, startTime=start, filterPattern='{ $.hourly_check = "done" }',
            **({"nextToken": token} if token else {}),
        )
        for e in page["events"]:
            if newest is None or e["timestamp"] >= newest["timestamp"]:
                newest = e
        token = page.get("nextToken")
        if not token:
            break
    return None if newest is None else json.loads(newest["message"])


AREAS = {"database": "the database", "budget": "the cost", "forecast": "the cost"}


def _place(problem):
    """Where a problem sits: (server, area, thing). An unread area or server has no thing."""
    target, kind, thing = problem.split(":", 2)
    if kind == "unread":
        return target, None if thing == "all" else thing, None
    # Everything about one database is one thing, and so is a budget with its forecast.
    return target, AREAS.get(kind, "the servers"), "" if kind == "database" else thing


def _same_place(earlier, now):
    """Does the problem `now` leave the `earlier` one open? An unread area covers everything in it."""
    return all(a == b or a is None or b is None for a, b in zip(_place(earlier), _place(now)))


def settle(first, last, before):
    """(open problems, problems not settled) from two looks and the names the last run left open."""
    # Twice not fine at the same thing is confirmed, also when it fails in a different way the second time.
    confirmed = {
        name: text for name, text in last.items()
        if name in first or (_place(name)[2] is not None and any(_place(f) == _place(name) for f in first))
    }
    unsettled = {name: text for name, text in last.items() if name not in confirmed}
    problems = dict(confirmed)
    for earlier in before:
        if any(_place(earlier) == _place(name) for name in confirmed):
            continue
        still = [name for name in last if _same_place(earlier, name)]
        if still:
            problems[earlier] = f"{last[sorted(still)[0]]} An earlier problem there ({earlier.split(':', 1)[1]}) counts as still open."
    return problems, unsettled


def compose(problems, unsettled, before, facts, now, daily):
    """(subject, text) or None when no mail is due."""
    names = sorted(problems)
    changed = names != sorted(before) if before is not None else bool(names)
    if not changed and not daily:
        return None
    if names:
        subject = f"OSRA servers: {len(names)} problem{'s' if len(names) > 1 else ''}"
    elif unsettled:
        subject = "OSRA servers: one check is not settled"
    elif changed:
        subject = "OSRA servers: fine again"
    else:
        subject = "OSRA servers: all fine"
    lines = [now.astimezone(UAE).strftime("%a %d %b %Y, %H:%M UAE time"), ""]
    if names:
        lines += [f"- {problems[n]}" for n in names] + [""]
    if unsettled:
        lines += [f"- Seen only once, the next check decides: {unsettled[n]}" for n in sorted(unsettled)] + [""]
    for target, seen in facts.items():
        lines.append(f"{target}: " + ("; ".join(seen) if seen else "nothing could be read"))
    lines += ["", "This check only reads. It runs every hour and mails when something changes, and once a day."]
    return subject, "\n".join(lines)


def unclear_mail(unsettled, now):
    lines = [now.astimezone(UAE).strftime("%a %d %b %Y, %H:%M UAE time"), ""]
    lines += ["Two hours in a row the check found something that it could not confirm. This hour:", ""]
    lines += [f"- Seen once, not confirmed: {unsettled[n]}" for n in sorted(unsettled)]
    return "OSRA servers: the checks have been unclear for two hours", "\n".join(lines)


def run(targets, clients_for, logs, group, publish, daily_hour, now=None, sleep=time.sleep, emit=print):
    now = now or datetime.now(timezone.utc)
    first, facts = look(targets, clients_for, now)
    last = first
    if first:
        sleep(SECOND_LOOK_SECONDS)
        last, facts = look(targets, clients_for, now + timedelta(seconds=SECOND_LOOK_SECONDS))

    unread = None
    try:
        earlier = last_run(logs, group, now)
    except Exception as exc:  # noqa: BLE001 - not knowing the last run must never hide a problem
        earlier, unread = None, _name(exc)
    before = None if earlier is None else earlier["problems"]

    problems, unsettled = settle(first, last, before or [])
    # Not settled twice in a row at the same place is a problem, and so is one with no last run to compare with.
    counts = {
        name: text for name, text in unsettled.items()
        if earlier is None or any(_same_place(e, name) for e in earlier.get("unsettled", []))
    }
    problems.update(counts)
    unsettled = {name: text for name, text in unsettled.items() if name not in counts}

    mail = compose(problems, unsettled, before, facts, now, daily=now.hour == daily_hour)
    unclear = bool(unsettled and earlier and earlier.get("unsettled"))
    mails = [mail] if mail else []
    if unclear and not earlier.get("unclear"):
        mails.append(unclear_mail(unsettled, now))
    for each in mails:
        # Before the log line: if the mail fails, the next run still sees a change and tries again.
        refused = None
        try:
            publish(*each)
        except Exception as exc:  # noqa: BLE001
            refused = _name(exc)
        if refused:
            # Outside the `except`, so that the provider's own text is not carried along into the log.
            raise RuntimeError(f"the mail was not sent ({refused})")
    result = {"hourly_check": "done", "problems": sorted(problems), "unsettled": sorted(unsettled), "mailed": bool(mails)}
    if unclear:
        result["unclear"] = True
    if unread:
        result["last_run_unread"] = unread
    emit(json.dumps(result))
    return result


def handler(_event, _context):
    import boto3
    from botocore.config import Config

    config = Config(connect_timeout=5, read_timeout=10, retries={"max_attempts": 3, "mode": "standard"})
    settings = json.loads(os.environ["CHECK_SETTINGS"])

    def clients_for(target):
        session = boto3.Session()
        if target.get("role_arn"):
            c = boto3.client("sts", config=config).assume_role(
                RoleArn=target["role_arn"], RoleSessionName="osra-hourly-check", DurationSeconds=900
            )["Credentials"]
            session = boto3.Session(c["AccessKeyId"], c["SecretAccessKey"], c["SessionToken"])
        clients = {n: session.client(n, region_name=target["region"], config=config) for n in ("ecs", "elbv2", "rds", "cloudwatch")}
        clients["budgets"] = session.client("budgets", region_name="us-east-1", config=config)
        return clients

    sns = boto3.client("sns", config=config)
    return run(
        settings["targets"], clients_for, boto3.client("logs", config=config), os.environ["AWS_LAMBDA_LOG_GROUP_NAME"],
        lambda subject, text: sns.publish(TopicArn=os.environ["TOPIC_ARN"], Subject=subject, Message=text),
        settings["daily_hour_utc"],
    )
