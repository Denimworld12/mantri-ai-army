#!/usr/bin/env python3
"""A stand-in for `mantri-court serve --stdio`, for the frame's tests and its
Windows smoke run: it greets, takes commands and answers with events in the
court contract's JSON, as the real engine does with a stand-in `claude`
behind it, and ends when its input closes. It runs on Windows, in WSL and on
a Mac, with nothing but Python 3.

    fake-engine.py serve --stdio

Settings, for the tests:
    FAKE_ENGINE_CONTRACT  the contract it says it speaks (34)
    FAKE_ENGINE_REFUSE    refuse to open, with this reason
    FAKE_ENGINE_CRASH     end with status 3 after this many commands
    FAKE_ENGINE_LOG       a file to write each line it is given to

An order whose text starts with "fail" fails; any other is reported on.
"""
import json
import os
import sys
import time
import uuid

CONTRACT = int(os.environ.get("FAKE_ENGINE_CONTRACT", "34"))
EPOCH_2001 = 978307200  # Swift's dates count seconds from 2001


def now():
    return time.time() - EPOCH_2001


def say(value):
    sys.stdout.buffer.write((json.dumps(value) + "\n").encode())
    sys.stdout.buffer.flush()


def note(text):
    sys.stderr.write(text + "\n")
    sys.stderr.flush()


COURT = [
    {"id": "mantri", "name": "MANTRI", "title": "Chief minister", "kind": "orchestrator"},
    {"id": "acharya", "name": "ACHARYA", "title": "Teacher and strategist", "kind": "agent"},
    {"id": "senapati", "name": "SENAPATI", "title": "Commander", "kind": "agent"},
    {"id": "sarathi", "name": "SARATHI", "title": "Charioteer", "kind": "service"},
    {"id": "doot", "name": "DOOT", "title": "Messenger", "kind": "service"},
]
CHOICE = {"courtDefault": "claude", "overrides": [], "switchesTools": True}
ABILITIES = {
    "canRemoveBuiltInTools": True, "listsModels": False, "resumes": True, "steering": "whileWorking",
    "commandConfinement": "proven", "editConfinement": "declared",
}
READY = {"ready": {"version": "2.1.348 (Claude Code)", "path": "/opt/fake/claude"}}


class Court:
    def __init__(self):
        self.workspace = None
        self.readiness = {"unknown": {}}
        self.orders = []  # OrderRecord
        self.started = now()

    def backends(self, readiness):
        def backend(id, name):
            return {
                "id": id, "displayName": name, "models": [], "readiness": readiness, "abilities": ABILITIES,
                "accounts": [{"id": id + ":ordinary", "backend": id, "label": "Ordinary sign-in", "readiness": readiness}],
                "signInHint": "Sign in with " + name + ".",
            }
        return [backend("claude", "Claude Code"), backend("codex", "Codex")]

    def persona(self, id, status="idle", detail=""):
        return {"persona": id, "status": status, "since": now(), "detail": detail}

    def snapshot(self):
        return {"snapshot": {"_0": {
            "contractVersion": CONTRACT, "court": COURT,
            "personas": [self.persona(p["id"]) for p in COURT],
            "orders": self.orders, "runningOrderIDs": [], "waitingOrderIDs": [], "keptWorktrees": [], "stalls": [],
            "readiness": self.readiness, "backends": self.backends(self.readiness), "backendChoice": CHOICE,
            **({"workspacePath": self.workspace} if self.workspace else {}),
        }}}

    def take(self, command):
        name = next(iter(command))
        values = command[name]
        if name == "refresh":
            say(self.snapshot())
        elif name in ("checkBackends", "checkBackendsAgain"):
            say({"readinessChanged": {"_0": {"checking": {}}}})
            self.readiness = READY
            say({"backendsChanged": {"_0": self.backends(READY), "_1": CHOICE}})
            say({"readinessChanged": {"_0": READY}})
        elif name == "chooseWorkspace":
            self.workspace = values["path"]
            say({"workspaceChanged": {"path": self.workspace}})
        elif name == "issueOrder":
            self.order(values["text"])
        elif name == "loadOrder":
            for record in self.orders:
                if record["order"]["id"] == values["orderID"]:
                    say({"orderLoaded": {"_0": record}})
        else:
            say({"notice": {"_0": "The stand-in engine does not do " + name + "."}})

    def order(self, text):
        if not self.workspace:
            say({"orderRefused": {"text": text, "reason": "Choose a working folder first."}})
            return
        order = {"id": str(uuid.uuid4()).upper(), "text": text, "workspacePath": self.workspace,
                 "status": "running", "createdAt": now()}
        say({"orderChanged": {"_0": dict(order)}})
        say({"personaChanged": {"_0": self.persona("mantri", "working", "Considering the order")}})
        time.sleep(0.3)
        record = {"order": order, "delegations": [], "activity": []}
        if text.lower().startswith("fail"):
            order.update(status="failed", endedAt=now(), failure="The stand-in engine was asked to fail.")
            say({"orderChanged": {"_0": dict(order)}})
        else:
            words = "My King, the stand-in engine heard: " + text
            activity = {"id": str(uuid.uuid4()).upper(), "orderID": order["id"], "persona": "mantri",
                        "kind": "said", "text": words, "at": now()}
            say({"activity": {"_0": activity}})
            order.update(status="reported", endedAt=now())
            say({"orderChanged": {"_0": dict(order)}})
            report = {"id": str(uuid.uuid4()).upper(), "orderID": order["id"], "text": words, "createdAt": now()}
            say({"reportArrived": {"_0": report}})
            record.update(report=report, activity=[activity])
        say({"personaChanged": {"_0": self.persona("mantri")}})
        self.orders.insert(0, record)


def main():
    if sys.argv[1:] != ["serve", "--stdio"]:
        note("usage: fake-engine.py serve --stdio")
        return 2
    if os.environ.get("FAKE_ENGINE_REFUSE"):
        say({"refused": {"reason": os.environ["FAKE_ENGINE_REFUSE"]}})
        return 2
    say({"hello": {"contractVersion": CONTRACT}})
    log = open(os.environ["FAKE_ENGINE_LOG"], "a") if os.environ.get("FAKE_ENGINE_LOG") else None
    crash = int(os.environ.get("FAKE_ENGINE_CRASH", "0"))
    court, greeted, taken = Court(), False, 0
    for raw in sys.stdin.buffer:
        line = raw.decode().strip()
        if log:
            log.write(line + "\n")
            log.flush()
        if not line:
            continue
        message = json.loads(line)
        if not greeted:
            if message != {"hello": {"contractVersion": CONTRACT}}:
                say({"refused": {"reason": "The client's first line was not this court's hello: " + line}})
                return 2
            greeted = True
            continue
        court.take(message)
        taken += 1
        if crash and taken >= crash:
            note("The stand-in engine crashed, as it was asked to.")
            return 3
    note("The stand-in engine's input closed; it ends.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
