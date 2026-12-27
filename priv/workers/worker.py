# The other end of a box written in Python.
# One line of JSON in, one line of JSON out, for as long as the box lives.
import json
import sys

answers = sys.stdout
# what the box's code prints must not be taken for an answer
sys.stdout = sys.stderr

box = None


def say(answer):
    answers.write(json.dumps(answer) + "\n")
    answers.flush()


for line in sys.stdin:
    try:
        m = json.loads(line)
        op = m["op"]
        if op == "load":
            names = {}
            exec(compile(m["source"], "box.py", "exec"), names)
            if not callable(names.get("handle")):
                raise NameError("the source defines no function named handle")
            box = names
            say({"ok": True})
        elif op == "init":
            say({"state": box["init"](m["config"]) if callable(box.get("init")) else None})
        elif op == "handle":
            answer = box["handle"](m["port"], m["payload"], m["state"])
            if answer is None:
                raise ValueError("handle returned nothing")
            say(answer)
        else:
            raise ValueError("unknown op " + op)
    except SyntaxError as e:
        say({"error": "line %s: SyntaxError: %s" % (e.lineno, e.msg)})
    except Exception as e:
        say({"error": "%s: %s" % (type(e).__name__, e)})
