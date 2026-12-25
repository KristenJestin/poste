"""Invented bots in place of the user's, to see every state and every card in the island: the settings
page turns them on ("examples" in ~/.config/poste/flottille.json) and Flottille.qml then calls this
instead of `flottille`. It answers the same commands, asks Flottille only to draw faces (its sailors),
and sends nothing anywhere: what is answered here changes a file of the runtime folder. A bot that was
answered works a moment, says so, then goes back to what it shows.

    examples.py <asks|states> <arguments of flottille>"""
import fcntl, json, os, subprocess, sys, time

FOLDER = os.path.join(os.environ.get("XDG_RUNTIME_DIR") or "/nonexistent", "poste-flottille-examples")
LOOKS = ["deckhand", "sea-dog", "dandy"]
LONG = """**The survey is done: she can sail, not as we thought.**

- The mast holds, but the rigging must be changed before the next storm, all of it.
- The hull has two leaks, a small one and one that needs a week out of the water.
- The rudder is fine.

A false repair is worse than none, so I would start with the hull, then the rigging, and leave the paint for \
later. It takes three weeks with the crew we have, two if the shipyard lends us hands. I wait for your word \
before I order the wood."""
FIRST = "The sails are **mended**. I start on the hull now, see [the plan](https://example.com)."


def option(label, description=""):
    return {"label": label, "description": description}


SHIPYARD = {"question": "The hull leaks: what do we do? I would go to the shipyard first.",
            "options": [option("The shipyard first", "A week out of the water, then we sail"),
                        option("Put it aside", "The survey stays in the log, we come back to it"), option("Give up")]}
CREW = {"question": "Who comes aboard?", "multiple": True, "options": [option("The cook"), option("The carpenter"), option("The cat")]}


def request(says, reasons, **more):
    return {"tool": "Bash", "says": [says], "reasons": reasons, "words": "example", **more}


# name, expression, what it said and was not seen, its questions, its requests
CASES = {
    "asks": [
        ("Question", "asking", [], [SHIPYARD], []),
        ("Open question", "asking", [], [{"question": "What shall we call the ship?"}], []),
        ("Several choices", "asking", [], [CREW], []),
        ("Two questions", "asking", [], [{**CREW, "multiple": False}, SHIPYARD], []),
        ("Message and question", "asking", [LONG], [SHIPYARD], []),
        ("Request", "asking", [], [], [request("git push origin main", ["It writes outside the ship"])]),
        ("Request of a session", "asking", [], [], [request("rm -r old-sails/", ["It removes files"], led=True)]),
        ("Long request", "asking", [], [], [request("cat > log.md\n" + LONG * 3, ["It writes a file"], cut=True)]),
        ("Seen in Flottille only", "asking", [], [], []),
    ],
    "states": [
        ("Question", "asking", [], [SHIPYARD], []),
        ("Message", "unread", [FIRST], [], []),
        ("Long message", "unread", [LONG], [], []),
        ("Three messages", "unread", [FIRST, "The cook is back.", "We can sail tomorrow."], [], []),
        ("Working, a message not seen", "busy", [FIRST], [], []),
        ("At rest", "awake", [], [], []),
        ("Working", "busy", [], [], []),
        ("Waiting for its sessions", "waiting", [], [], []),
        ("Asleep", "asleep", [], [], []),
        ("Usage limit", "blocked", [], [], []),
        ("Starting", "loading", [], [], []),
        ("Unreachable", "offline", [], [], []),
        ("Refuses what you send", "awake", [], [], []),
    ],
}


def fresh(group, at, seq):
    name, expression, news, questions, requests = CASES[group][at]
    messages = [{"seq": seq + i, "from": "agent", "kind": "message", "text": text} for i, text in enumerate(news or [FIRST])]
    ask = seq + len(messages)
    if questions:
        messages.append({"seq": ask, "from": "agent", "kind": "question", "text": "", "questions": questions})
    return {"id": "example-%d" % at, "name": name, "look": LOOKS[at % 3], "expression": expression, "messages": messages,
            "unread": [m["seq"] for m in messages if news or m["kind"] == "question"],
            "questions": [{"seq": ask, "questions": questions}] if questions else [],
            "requests": [{**r, "number": seq + i} for i, r in enumerate(requests)]}


def since(bot):
    return 1 if any(m["seq"] in bot["unread"] and m["kind"] == "message" for m in bot["messages"]) else None


class State:
    """The file, held while it is changed."""
    def __enter__(self):
        os.makedirs(FOLDER, exist_ok=True)
        self.file = open(os.path.join(FOLDER, "state.json"), "a+", encoding="utf-8")
        fcntl.flock(self.file, fcntl.LOCK_EX)
        self.file.seek(0)
        text = self.file.read()
        self.doc = json.loads(text) if text else {"bots": [], "events": [], "later": [], "seq": 0}
        self.before = json.dumps(self.doc)
        return self

    def __exit__(self, *failed):
        after = json.dumps(self.doc)
        if not failed[0] and after != self.before:
            self.file.seek(0)
            self.file.truncate()
            self.file.write(after)
        self.file.close()

    def bot(self, id):
        return next((b for b in self.doc["bots"] if b["id"] == id), None) or sys.exit("No such bot")

    def seq(self):
        self.doc["seq"] += 10
        return self.doc["seq"]

    def turn(self, bot, expression):
        bot["expression"] = expression
        self.doc["events"].append({"name": "bot.state", "data": {"bot": bot["id"], "expression": expression, "unread_since": since(bot)}})

    def later(self, bot, seconds, what, text=""):
        self.doc["later"] = [o for o in self.doc["later"] if o["bot"] != bot["id"]]
        self.doc["later"].append({"bot": bot["id"], "at": time.time() + seconds, "what": what, "text": text})

    def answered(self, bot, text):
        """The bot goes on when it waits for nothing more."""
        if bot["questions"] or bot["requests"]:
            return
        self.turn(bot, "busy")
        self.later(bot, 5, "says", text)


def watch(group):
    with State() as state:
        state.doc = {"bots": [], "events": [], "later": [], "seq": 0}
        state.doc["bots"] = [fresh(group, i, state.seq()) for i in range(len(CASES[group]))]
    print(json.dumps({"name": "watch.started", "data": {}}), flush=True)
    island = os.getppid()
    while os.getppid() == island:   # an island that was killed leaves nothing running
        time.sleep(0.2)
        with State() as state:
            now = time.time()
            due = [o for o in state.doc["later"] if o["at"] <= now]
            state.doc["later"] = [o for o in state.doc["later"] if o["at"] > now]
            for o in due:
                bot = state.bot(o["bot"])
                if o["what"] == "says":
                    seq = state.seq()
                    bot["messages"].append({"seq": seq, "from": "agent", "kind": "message", "text": o["text"]})
                    bot["unread"].append(seq)
                    state.doc["events"].append({"name": "bot.reaction", "data": {"bot": bot["id"], "reaction": "done"}})
                    state.turn(bot, "unread")
                else:
                    at = state.doc["bots"].index(bot)
                    state.doc["bots"][at] = bot = fresh(group, at, state.seq())
                    state.turn(bot, bot["expression"])
            events, state.doc["events"] = state.doc["events"], []
        for event in events:
            print(json.dumps(event), flush=True)


def main(group, args):
    if args[0] == "--no-start":
        args = args[1:]
    if args[0] == "--machine":
        args = args[2:]
    if args[0] == "watch":
        watch(group)
        return
    if args[:2] == ["bot", "face"]:
        with State() as state:
            look = state.bot(args[2])["look"]
        sys.exit(subprocess.run(["flottille", "--no-start", "bot", "face", "--look", look, *args[3:]]).returncode)
    with State() as state:
        if args[:2] == ["bot", "list"]:
            print(json.dumps({"bots": [{"id": b["id"], "name": b["name"], "expression": b["expression"], "unread_since": since(b),
                                        "appearance": {"kind": "face", "look": b["look"]}} for b in state.doc["bots"]]}))
        elif args[:2] == ["bot", "send"]:
            bot = state.bot(args[3])
            if bot["name"].startswith("Refuses"):
                sys.exit("This bot was asked to refuse, to see what a failure looks like")
            state.answered(bot, "You wrote: %s" % args[4])
        elif args[:2] == ["notifications", "read"]:
            seq = int(args[2])
            for bot in state.doc["bots"]:
                if seq in bot["unread"]:
                    bot["unread"].remove(seq)
                    if bot["expression"] in ("unread", "busy") and not bot["unread"]:
                        state.turn(bot, "awake" if bot["expression"] == "unread" else "busy")
                        state.later(bot, 12, "again")
        elif args[0] == "notifications":
            print(json.dumps({"notifications": [
                {"id": m["seq"], "session": b["id"], "question" if m["kind"] == "question" else "event": m["seq"]}
                for b in state.doc["bots"] for m in b["messages"] if m["seq"] in b["unread"]]}))
        elif args[:2] == ["agent", "messages"]:
            print(json.dumps({"messages": state.bot(args[2])["messages"]}))
        elif args[:2] == ["agent", "tree"]:
            bot = state.bot(args[2])
            print(json.dumps({"agents": [{"agent": {"id": bot["id"], "title": bot["name"]}, "questions": bot["questions"]},
                                         {"agent": {"id": bot["id"] + "-session", "title": "Clear the hold"}}]}))
        elif args[:2] == ["agent", "answer"]:
            bot = state.bot(args[2])
            given = [a.removeprefix("--answer=") for a in args if a.startswith("--answer=")]
            bot["questions"] = []
            state.answered(bot, "You answered: %s" % "; ".join(given))
        elif args[0] == "approvals":
            print(json.dumps({"requests": [{**r, "agent": b["id"] + ("-session" if r.get("led") else "")}
                                           for b in state.doc["bots"] for r in b["requests"]]}))
        elif args[0] in ("approve", "deny"):
            for bot in state.doc["bots"]:
                if any(r["number"] == int(args[1]) for r in bot["requests"]):
                    bot["requests"] = [r for r in bot["requests"] if r["number"] != int(args[1])]
                    state.answered(bot, "You allowed it" if args[0] == "approve" else "You denied it")


main(sys.argv[1], sys.argv[2:])
