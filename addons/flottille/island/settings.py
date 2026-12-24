"""The page of the add-on in the island's settings (island.json, key `settings`): which bots this
machine shows. Hidden is Flottille's own setting (`flottille bot hide`): its window hides them too."""
import json, subprocess, sys


def flottille(*args):
    done = subprocess.run(["flottille", "--no-start", *args], capture_output=True, text=True, timeout=30)
    if done.returncode:
        sys.exit(done.stderr.strip().removeprefix("flottille: ") or "Flottille failed (%d)" % done.returncode)
    return done.stdout


if len(sys.argv) == 4 and sys.argv[1] == "set":
    flottille("bot", "unhide" if json.loads(sys.argv[3]) is True else "hide", sys.argv[2])
else:
    bots = json.loads(flottille("bot", "list", "--json"))["bots"]
    rows = [{"id": b["id"], "type": "switch", "title": b["name"], "subtitle": b.get("machine") or "", "value": not b.get("hidden")}
            for b in bots]
    note = {"id": "note", "type": "note", "title": "Bots shown on this machine, here and in Flottille's window"
            if rows else "No bots"}
    print(json.dumps({"saved": "Flottille", "rows": [note] + rows}))
