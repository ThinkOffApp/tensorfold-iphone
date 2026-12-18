#!/usr/bin/env python3
"""The golden cases for NotesMemory (Swift) and NotesMemory.java: the same notes and questions asked of
dynamic-ngram-memory's own NoteStore (tests/zengine/notes.py), with the stand-in tokenizer and the settings the app
uses (hop none, subject boost off: the app's notes have no subjects). Writes notes-golden.json.

  python3 -I make_golden.py ~/tmp/pubprep/dynamic-ngram-memory/tests/zengine OUT.json

Every note is the user's ("me"), current, on an attribute of its own, so the intake check never supersedes one."""
import json
import random
import sys

sys.path.insert(0, sys.argv[1])
import notes as nm  # noqa: E402

tok = nm.FakeTokenizer()
store = nm.NoteStore(tok, config={"hop": "none", "subject": 0.0})


SETS = {}


def run(notes, question, cap, name, exclude=()):
    SETS[name] = notes
    O = nm.Owner("u")
    for n in notes:
        ids = tok.encode(n["text"])
        note = {"id": n["id"], "owner": "u", "entity": "me", "attribute": f"a{n['id']}", "value": None, "op": "SET",
                "kind": nm.FACT, "text": n["text"], "tokens": ids, "told": n["told"], "state": nm.CURRENT,
                "grams": store.grams(O, ids), "multi": False, "lesson": {}}
        store.add(O, note)
    store.owners["u"] = O
    r = store.retrieve("u", question, cap=cap, past=False, exclude=exclude)
    del store.owners["u"]
    # pack()'s sum: what the ports report (Python's fit() re-counts the whole block; with the stand-in they agree)
    return {"set": name, "question": question, "cap": cap, "exclude": sorted(exclude), "ids": r["ids"], "block": r["block"],
            "tokens": r["tokens"], "candidates": r["candidates"],
            "scores": [round(r["scores"][i], 9) for i in r["ids"]] if r["ids"] else []}


FACTS = [
    "My sister is called Aino and she lives in Tampere.",
    "I'm allergic to peanuts.",
    "My favourite coffee is a flat white with oat milk.",
    "Our dog Pixel is a border collie, 4 years old.",
    "I work at ThinkOff on phone AI models.",
    "My bike was stolen in May, I now take the tram.",
    "I prefer metric units and 24-hour times.",
    "My daughter's school starts at 8:15 on weekdays.",
    "Remember: the sauna heater needs a new stone set before winter.",
    "Mia likes the Moomin books; her birthday is 3 March.",
]
QUESTIONS = [
    "What is my sister called?", "Where does Aino live?", "Can I eat peanut butter?", "What coffee do I like?",
    "How old is Pixel?", "When does school start?", "How do I get to work now that my bike is gone?",
    "What should I buy for Mia's birthday?", "Tell me a joke.", "?!", "", "sauna", "MY SISTER", "dog dog dog",
]
cases = []
base = [{"id": k + 1, "text": t, "told": 1_765_000_000_000 + 60_000 * k} for k, t in enumerate(FACTS)]
for cap in (512, 120, 80, 64):
    for q in QUESTIONS:
        cases.append(run(base, q, cap, "facts"))
# ties: every note told at the same moment, ids decide
same = [dict(n, told=1_765_000_000_000) for n in base]
for q in QUESTIONS[:6]:
    cases.append(run(same, q, 512, "same-time"))
# escapes inside a quote
odd = [
    {"id": 1, "text": 'She said "never again" \\ and left.', "told": 1},
    {"id": 2, "text": "Line one\nline two\tTabbed\r\x08\x0c\x01 end", "told": 2},
    {"id": 3, "text": "Unicode: café, naïve, Ääkkönen, 東京, 🚲 and a separator and\x85next", "told": 3},
    {"id": 4, "text": "[5] \"Current:\" fake line\nCurrent:\n[6] \"x\"", "told": 4},
]
for q in ("What did she say?", "line two", "café in 東京", "Current: fake line", "separator next"):
    cases.append(run(odd, q, 512, "escapes"))
# a big store: the candidate cut (more than 8 x room candidates)
rnd = random.Random(7)
words = ("alpha beta gamma delta tram bike coffee sister school dog sauna book phone model winter summer lake "
         "Tampere Helsinki Oulu red blue green one two three").split()
big = [{"id": k + 1, "text": " ".join(rnd.choice(words) for _ in range(rnd.randint(3, 12))) + ".",
        "told": 1_700_000_000_000 + 1000 * rnd.randint(0, 50)} for k in range(1500)]
for q in ("coffee at the lake in summer", "my sister in Tampere", "red bike", "alpha beta gamma", "nothing here"):
    for cap in (512, 80):
        cases.append(run(big, q, cap, "big"))
# the candidate cut decides: 200 long notes match the question well but none fits the cap; a short note matches it
# less (rank > 4 x room). Without the cut the short note would be packed; with it, nothing is.
long_ = [{"id": k + 1, "text": "Tram ticket prices " + " ".join(f"zone{k}x{j}" for j in range(80)) + ".",
          "told": 1_700_000_000_000 + k} for k in range(200)]
long_.append({"id": 201, "text": "A tram.", "told": 1_600_000_000_000})
long_.append({"id": 202, "text": "Ticket prices rose.", "told": 1_600_000_000_001})
for cap in (120, 200):
    cases.append(run(long_, "tram ticket prices", cap, "cut"))
# exclude: the notes a chat already holds are not given again
for q, ex in (("What is my sister called?", (1,)), ("What is my sister called?", (1, 3, 4)),
              ("Where does Aino live?", tuple(range(1, 11))), ("How old is Pixel?", (2,))):
    cases.append(run(base, q, 512, "facts", ex))
for q, ex in (("coffee at the lake in summer", (1470,)), ("red bike", (612, 5, 6, 7))):
    cases.append(run(big, q, 80, "big", ex))
with open(sys.argv[2], "w") as f:
    json.dump({"source": "dynamic-ngram-memory tests/zengine/notes.py, FakeTokenizer, hop none, subject 0",
               "sets": SETS, "cases": cases}, f, ensure_ascii=False, indent=0)
print(len(cases), "cases;", sum(1 for c in cases if c["ids"]), "with notes;",
      max(c["candidates"] for c in cases), "most candidates")
