/**
 * Port of claude/hook-stop.sh: show a desktop notification and ring the
 * terminal bell when pi finishes a turn or waits for user input
 */
import { basename } from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

export default (pi: ExtensionAPI) => {
  /** Send desktop alert and terminal bell (for tmux and Ghostty audio) */
  const notify = async (title: string, cwd: string) => {
    const dir = basename(cwd);
    await Promise.all([
      (process.platform === "darwin"
        ? // Pass text as argv so that quotes in the dir name can't break
          // AppleScript
          pi.exec("osascript", [
            "-e",
            "on run argv",
            "-e",
            "display notification (item 1 of argv) with title (item 2 of argv)",
            "-e",
            "end run",
            dir,
            title,
          ])
        : // Ignore failure on headless sessions without a notification daemon
          pi.exec("notify-send", [title, dir])
      ).catch(() => {}),
      pi
        .exec("sh", [
          "-c",
          process.env.TMUX
            ? `printf '\\a' > "$(tmux display-message -p '#{pane_tty}')"`
            : "printf '\\a' > /dev/tty",
        ])
        .catch(() => {}),
    ]);
  };

  // `agent_end` can still be followed by retries, compaction, or queued
  // follow-ups, so wait for `agent_settled`
  pi.on("agent_settled", async (_event, ctx) => {
    // Skip in `-p` and RPC modes where nobody is waiting at a terminal
    if (ctx.hasUI) {
      await notify("pi finished", ctx.cwd);
    }
  });

  // Notify when the question extension prompts the user for input
  pi.on("tool_call", async (event, ctx) => {
    if (ctx.hasUI && event.toolName === "ask_user_question") {
      await notify("pi needs input", ctx.cwd);
    }
  });
};
