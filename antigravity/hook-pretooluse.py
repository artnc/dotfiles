#!/usr/bin/env python3

import difflib
import json
import os
import subprocess
import sys
import tempfile

# Read hook input. Resolve relative paths against the agent's working directory,
# since Antigravity runs hooks in the directory that contains `hooks.json`
# https://antigravity.google/docs/hooks
hook_input = json.load(sys.stdin)
os.chdir(hook_input.get("cwd") or ".")
args = hook_input["toolCall"]["args"]

# Ignore tools without a target file path (e.g. an open session whose cached
# `hooks.json` still routes `run_command` here)
if not (path := args.get("Path") or args.get("TargetFile")):
    print('{"decision": "allow"}')
    sys.exit(0)

# Read the pre-edit file, which doesn't exist yet for new files. Replace bytes
# that aren't UTF-8 so that such files don't crash the hook. Gemini 4 models
# call `write_file` and `edit_file`, whose argument names differ from those of
# the `write_to_file` and `*replace_file_content` tools that the docs list
file = os.path.expanduser(path)
try:
    old = open(file, encoding="utf-8", errors="replace").read()
except OSError:
    old = ""

# Simulate the edit, since Antigravity's PostToolUse hooks can't send feedback
# to the model. `edit_file` (`Target`) always replaces every occurrence, while
# `*replace_file_content` (`TargetContent`) only does so when `AllowMultiple` is
# true
if (written := args.get("Content", args.get("CodeContent"))) is None:
    content = old
    for c in args.get("Edits") or args.get("ReplacementChunks") or [args]:
        content = content.replace(
            c.get("Target", c.get("TargetContent")),
            c.get("Replacement", c.get("ReplacementContent")),
            -1 if "Target" in c or c.get("AllowMultiple") else 1,
        )
else:
    content = old + written if args.get("Append") else written

# Run the comment check on a temp copy of the post-edit file. Keep the extension
# because the check picks its column limit by language. Check every line of an
# overwritten file like the Claude hook does, but only the lines that an edit or
# append changes, since a search for the new text would also flag unrelated
# lines that contain it
with tempfile.NamedTemporaryFile("w", encoding="utf-8", suffix=os.path.splitext(file)[1]) as f:
    f.write(content)
    f.flush()
    r = subprocess.run(
        [f"{os.path.dirname(__file__)}/../claude/hook-posttooluse.py"],
        capture_output=True,
        input=json.dumps(
            {
                "tool_input": {
                    "file_path": f.name,
                    **(
                        {
                            "touched_lines": [
                                j
                                for tag, _, _, j1, j2 in difflib.SequenceMatcher(
                                    None, old.split("\n"), content.split("\n")
                                ).get_opcodes()
                                if tag != "equal"
                                for j in range(j1, j2)
                            ]
                        }
                        if written is None or args.get("Append")
                        else {"content": content}
                    ),
                }
            }
        ),
        text=True,
    )

# Block the edit so that the model retries it with reflowed comments
print(
    json.dumps(
        {
            "decision": "deny",
            "reason": "Didn't apply this edit. Retry it after you fix the problem below. Line numbers are as they'd be after the edit.\n"
            + r.stderr.replace(f.name, file),
        }
        if r.returncode == 2
        else {"decision": "allow"}
    )
)
