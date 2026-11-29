/**
 * Port of opencode/plugins/comment-length.js: after each edit/write, flag
 * over-long comment lines so that the model reflows them itself instead of
 * letting the code formatter chop them. Reuses claude/hook-posttooluse.py by
 * feeding it Claude-style JSON payloads on stdin
 */
import { spawnSync } from "node:child_process";
import { realpathSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import {
  type EditToolInput,
  type ExtensionAPI,
  type WriteToolInput,
  isEditToolResult,
  isWriteToolResult,
} from "@earendil-works/pi-coding-agent";

/** Find the shared checker relative to this repo, wherever it's cloned */
const checker = resolve(
  realpathSync(dirname(fileURLToPath(import.meta.url))),
  "../../claude/hook-posttooluse.py",
);

export default (pi: ExtensionAPI) => {
  pi.on("tool_result", (event, ctx) => {
    if (
      event.isError ||
      (!isEditToolResult(event) && !isWriteToolResult(event))
    ) {
      return;
    }

    // Expand `~` the way pi's own resolveToCwd() does (it isn't exported), or
    // the hook would stat a path like `<cwd>/~/foo.ts` and silently pass
    const file = resolve(
      ctx.cwd,
      (event.input.path as string).replace(/^~(?=\/|$)/, homedir()),
    );

    // Prefer diff line numbers for edits so that duplicate text doesn't flag
    // untouched lines and formatter rewrites don't hide violations
    const inputs = (() => {
      if (isWriteToolResult(event)) {
        return [
          { content: (event.input as WriteToolInput).content, file_path: file },
        ];
      }
      const details = event.details as
        | { diff?: string; patch?: string }
        | undefined;
      if (details?.patch) {
        let line: number | undefined;
        const touched: number[] = [];
        for (const text of details.patch.split("\n")) {
          const hunk = /^@@ -\d+(?:,\d+)? \+(\d+)(?:,\d+)? @@/.exec(text);
          if (hunk) {
            line = Number(hunk[1]) - 1;
            continue;
          }
          if (line === undefined) {
            continue;
          }
          if (text.startsWith("+")) {
            touched.push(line++);
          } else if (text.startsWith(" ")) {
            line++;
          }
        }
        return touched.length
          ? [{ file_path: file, touched_lines: touched }]
          : [];
      }
      if (details?.diff) {
        const touched: number[] = [];
        for (const text of details.diff.split("\n")) {
          const added = /^\+\s*(\d+)\b/.exec(text);
          if (added) {
            touched.push(Number(added[1]) - 1);
          }
        }
        return touched.length
          ? [{ file_path: file, touched_lines: touched }]
          : [];
      }
      return [
        ...new Set((event.input as EditToolInput).edits.map(e => e.newText)),
      ].map(text => ({ file_path: file, new_string: text }));
    })();

    // Run the Claude hook (exit code 2 means violations). spawnSync instead of
    // pi.exec() because the latter ignores stdin, so cap runtime with SIGKILL
    const violations = inputs.flatMap(input => {
      const result = spawnSync(checker, [], {
        encoding: "utf8",
        input: JSON.stringify({ tool_input: input }),
        killSignal: "SIGKILL",
        timeout: 5000,
      });
      return result.status === 2 ? [result.stderr.trim()] : [];
    });
    if (violations.length === 0) {
      return;
    }

    // Append the line list to the tool result so that the model fixes it
    return {
      content: [
        ...event.content,
        { text: violations.join("\n"), type: "text" },
      ],
    };
  });
};
