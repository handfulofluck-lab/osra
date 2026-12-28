"""Pictures of both web filter screens, in English and Arabic (#2238, row c1). Throwaway, never merged."""
import json, os, pathlib, re, subprocess, sys, time
import xml.etree.ElementTree as ET

PKG = "com.osratech.parent"
ACT = f"{PKG}/dev.familyshield.familyshield_parent.MainActivity"
TMP = os.environ["RUNNER_TEMP"]
CHILD = open(f"{TMP}/child").read().strip()
OUT = pathlib.Path("out"); OUT.mkdir(exist_ok=True)
arb = {l: json.load(open(f"apps/parent-app/lib/l10n/app_{l}.arb")) for l in ("en", "ar")}
KEYS = ["Pornography", "Gambling", "Drugs", "Violence", "Weapons", "Hate", "SelfHarm", "Dating", "SocialMediaNsfw",
        "ChatRandom", "ProxiesVpn", "Warez", "AiChatbots"]
step = 0


def adb(*a, check=False):
    return subprocess.run(["adb", *a], capture_output=True, text=True, check=check, timeout=180).stdout


def shell(c):
    return adb("shell", c)


def shot(name):
    with open(OUT / f"{name}.png", "wb") as f:
        subprocess.run(["adb", "exec-out", "screencap", "-p"], stdout=f, timeout=60)


def nodes():
    for _ in range(4):
        shell("uiautomator dump /sdcard/d.xml")
        x = adb("exec-out", "cat", "/sdcard/d.xml")
        try:
            return [n.attrib for n in ET.fromstring(x[x.index("<?xml"):]).iter("node")]
        except (ValueError, ET.ParseError):
            time.sleep(2)
    return []


def words(ns):
    return [t for n in ns for t in (n.get("text", ""), n.get("content-desc", ""), n.get("hint", "")) if t.strip()]


def box(n):
    a, b, c, d = map(int, re.findall(r"\d+", n["bounds"]))
    return (a + c) // 2, (b + d) // 2


def tap(n):
    x, y = box(n); shell(f"input tap {x} {y}"); time.sleep(3)


def find(ns, label):
    hits = [n for n in ns if label.lower() in (n.get("text", "").strip().lower(), n.get("content-desc", "").strip().lower())]
    return hits[-1] if hits else None


def log(name):
    global step
    step += 1
    shot(f"step-{step:02d}-{name}")
    ns = nodes()
    print(f"[{step:02d} {name}]", " | ".join(w.replace("\n", " / ")[:70] for w in words(ns))[:900], flush=True)
    return ns


def edits(ns):
    return sorted((n for n in ns if n.get("class") == "android.widget.EditText"), key=lambda n: box(n)[1])


def show_fields(when, ns):
    for n in edits(ns):
        secret = n.get("password") == "true"
        print(f"  field {when}: {n['bounds']} focused={n.get('focused')} password={secret}",
              f"length={len(n.get('text', ''))}" if secret else words([n]), flush=True)


def fill(which, text):
    """The field may move when the keyboard opens, so it is looked up again after each tap."""
    for attempt in range(3):
        hit = [n for n in edits(nodes()) if which(n)]
        if not hit:
            print("  no such field on the screen, scrolling", flush=True)
            shell("input swipe 540 1200 540 800 400"); time.sleep(2); continue
        tap(hit[0])
        focus = [n for n in edits(nodes()) if n.get("focused") == "true"]
        if focus and which(focus[0]):
            shell(f"input text {text}"); time.sleep(2)
            return
        show_fields(f"tap {attempt + 1} without focus", nodes())
    raise RuntimeError("a field didn't take the focus")


def sign_in():
    ns = log("start")
    b = find(ns, "Allow")
    if b: tap(b); ns = log("allowed")
    for _ in range(3):
        fields = [n for n in ns if n.get("class") == "android.widget.EditText"]
        if fields: break
        b = find(ns, "Sign in")
        if b: tap(b)
        else: time.sleep(5)
        ns = log("to-sign-in")
    for attempt in range(1, 4):
        show_fields("before", ns)
        fill(lambda n: n.get("password") != "true" and "http" not in " ".join(words([n])), "demo@osratech.com")
        fill(lambda n: n.get("password") == "true", os.environ["SEED_DEMO_PASSWORD"])
        ns = nodes(); show_fields("filled", ns)
        button = find(ns, "Sign in")
        adb("logcat", "-c")
        tap(button)
        for wait in range(4):
            shot(f"try-{attempt}-{wait}"); time.sleep(2)
        ns = log(f"after-sign-in-try-{attempt}")
        print("  app log:", adb("logcat", "-d", "-s", "flutter:V", "AndroidRuntime:E")[-1500:], flush=True)
        print("  server log:", "".join(open(f"{TMP}/server.log").readlines()[-6:])[:1800], flush=True)
        if not edits(ns): break
    for label in ("Allow", "Not now", "Later", "OK", "Continue"):
        b = find(ns, label)
        if b: tap(b); ns = log("after-" + label.replace(" ", "-"))


def open_filter():
    shell(f"am start -n {ACT} -a android.intent.action.VIEW -d http://c1.test/child/{CHILD}/web-filter"); time.sleep(8)


def look(build, lang):
    seen, last = [], None
    for i in range(1, 9):
        shot(f"{build}-{lang}-{i}")
        w = words(nodes()); seen += w
        if w == last: (OUT / f"{build}-{lang}-{i}.png").unlink(); break
        last = w
        shell("input swipe 540 1700 540 700 900"); time.sleep(2)
    blob = "\n".join(seen)
    names = {k: arb[lang]["category" + k] for k in KEYS}
    missing = [v for v in names.values() if v not in blob]
    optional = [x for x in ("LGBT", arb["ar"]["categoryLgbt"]) if x in blob]
    (OUT / f"{build}-{lang}.txt").write_text(blob)
    print(f"RESULT {build} {lang}: {13 - len(missing)} of 13 categories read, missing {missing}, optional category found: {bool(optional)}", flush=True)
    return not missing and not optional


shell("settings put secure show_ime_with_hard_keyboard 0")
shell("settings put global hide_error_dialogs 1")
shell("am broadcast -a android.intent.action.CLOSE_SYSTEM_DIALOGS")
time.sleep(30)
for _ in range(4):
    wait = find(nodes(), "Wait")
    if not wait: break
    print("the launcher was slow, waiting", flush=True); tap(wait); time.sleep(20)
ok = True
for build in ("store", "older"):
    adb("uninstall", PKG)
    print(adb("install", "-g", f"{TMP}/apk/{build}.apk"), flush=True)
    shell(f"cmd locale set-app-locales {PKG} --user 0 --locales en")
    shell(f"am start -n {ACT}"); time.sleep(20)
    try:
        sign_in()
        for lang in ("en", "ar"):
            if lang == "ar":
                shell(f"am force-stop {PKG}")
                shell(f"cmd locale set-app-locales {PKG} --user 0 --locales ar")
                shell(f"am start -n {ACT}"); time.sleep(15)
                log("arabic-home")
            open_filter()
            ok = look(build, lang) and ok
    except Exception as e:  # keep the other build's pictures
        print("STOPPED", build, repr(e), flush=True); log("stopped"); ok = False
sys.exit(0 if ok else 1)
