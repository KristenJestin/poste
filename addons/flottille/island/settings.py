"""The page of the add-on in the island's settings (island.json, key `settings`): when this machine
shows each bot. Hidden is Flottille's own setting (`flottille bot hide`): its window hides them too.
The rest is ours: ~/.config/poste/flottille.json, { "show": { <bot id>: "awake" or "calls" } }, read
by Flottille.qml; a bot it does not name shows all the time. "examples" in it: examples.py."""
import contextlib, fcntl, json, os, subprocess, sys

FILE = os.path.join(os.environ.get("XDG_CONFIG_HOME") or os.path.expanduser("~/.config"), "poste", "flottille.json")
OPTIONS = [{"value": "always", "label": "Always"}, {"value": "awake", "label": "Awake"},
           {"value": "calls", "label": "For me"}, {"value": "hidden", "label": "Hidden"}]
EXAMPLES = [{"value": "", "label": "Off"}, {"value": "asks", "label": "What they ask"}, {"value": "states", "label": "Their states"}]


def flottille(*args):
    done = subprocess.run(["flottille", "--no-start", *args], capture_output=True, text=True, timeout=30)
    if done.returncode:
        sys.exit(done.stderr.strip().removeprefix("flottille: ") or "Flottille failed (%d)" % done.returncode)
    return done.stdout


def read():
    try:
        with open(FILE, encoding="utf-8") as f:
            doc = json.load(f)
    except FileNotFoundError:
        return {}
    except ValueError:
        doc = None
    if not isinstance(doc, dict) or not isinstance(doc.get("show", {}), dict):
        sys.exit("%s cannot be read: correct it or remove it" % FILE)
    return doc


@contextlib.contextmanager
def locked():
    """One change at a time: two at once would each write without the other's."""
    folder = os.path.expanduser("~/.cache/poste")
    os.makedirs(folder, exist_ok=True)
    with open(os.path.join(folder, "flottille-settings.lock"), "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


def write(doc):
    # Through a link, the file it names; whole or not at all.
    path = os.path.realpath(FILE)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path + ".new", "w", encoding="utf-8") as f:
        f.write(json.dumps(doc, indent=2) + "\n")
    os.replace(path + ".new", path)


def main():
    if len(sys.argv) == 4 and sys.argv[1] == "set":
        bot, value = sys.argv[2], json.loads(sys.argv[3])
        if bot == "examples":
            if value not in [o["value"] for o in EXAMPLES]:
                sys.exit("Unknown choice: %s" % value)
            with locked():
                doc = read()
                doc.pop("examples", None)
                if value:
                    doc["examples"] = value
                write(doc)
            return
        if value not in [o["value"] for o in OPTIONS]:
            sys.exit("Unknown choice: %s" % value)
        if value == "hidden":
            flottille("bot", "hide", bot)
            return
        with locked():
            doc = read()
            show = doc.setdefault("show", {})
            if value != show.get(bot, "always"):
                show.pop(bot, None)
                if value != "always":
                    show[bot] = value
                write(doc)
        if any(b["id"] == bot and b.get("hidden") for b in json.loads(flottille("bot", "list", "--json"))["bots"]):
            flottille("bot", "unhide", bot)
        return
    doc = read()
    show = doc.get("show", {})
    rows = [{"id": b["id"], "type": "choice", "title": b["name"], "subtitle": b.get("machine") or "", "options": OPTIONS,
             "value": "hidden" if b.get("hidden") else show.get(b["id"], "always")}
            for b in json.loads(flottille("bot", "list", "--json"))["bots"]]
    note = {"id": "note", "type": "note", "title": "When each bot shows on this machine" if rows else "No bots"}
    if rows:
        note["subtitle"] = "Awake: not while it sleeps. For me: only with a message, a question or a request. " \
                           "Hidden: not here, nor in Flottille's window."
    print(json.dumps({"saved": "~/.config/poste/flottille.json", "rows": [note] + rows + [
        {"id": "examples", "type": "choice", "title": "Examples", "subtitle": "Invented bots in place of yours, to try each card",
         "options": EXAMPLES, "value": doc.get("examples", "")}]}))


main()
