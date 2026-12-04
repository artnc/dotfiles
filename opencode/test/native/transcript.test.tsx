import { expect, test } from "bun:test";
import { RGBA } from "@opentui/core";
import { testRender } from "@opentui/solid";
import stringWidth from "string-width";
import halfCellPadding from "../custom/half-cell-padding/tui.js";
import hideActivitySummary from "../custom/hide-activity-summary/tui.js";
import { nativeTranscript } from "./host-transcript.tsx";

const color = RGBA.fromValues(0.7, 0.7, 0.7, 1);
const message = {
  agent: "build",
  id: "assistant",
  model: { id: "test", providerID: "test" },
  type: "assistant",
};
const instructions =
  "Instructions updated: core/instructions, core/environment";

/** Supply deterministic state while rendering the real native row components */
const {
  ActivityGroup,
  AssistantFooter,
  InlineToolRow,
  Row,
  SessionNoticeMessageV2,
  SessionSwitchMessageV2,
} = nativeTranscript({
  AssistantRetry: () => null,
  Children: () => null,
  Locale: {
    duration: () => "2s",
    // Match native `Locale.titlecase()`, which the plugin mirrors for agents
    titlecase: s => s.replace(/\b\w/g, c => c.toUpperCase()),
  },
  PendingEntries: props =>
    props.pending.length > 0 ? <text>Allow this command?</text> : null,
  SessionTurn: { duration: () => 2000, tokensPerSecond: () => 0 },
  Spinner: props => <text>⋯ {props.children}</text>,
  errorMessage: e => e.message,
  stringValue: value => (typeof value === "string" ? value : undefined),
  stringWidth,
  summarizeActivity: node => ({ active: node.active, label: node.label }),
  use: () => ({
    anchors: { register: () => () => {} },
    legacyTurns: () => false,
    messageIndex: () => 0,
    models: () => [],
    sessionID: "test",
    terminal: { width: 100 },
    width: 100,
  }),
  useConfig: () => ({ data: { session: { tps: false } } }),
  useData: () => ({ session: { message: { list: () => [message] } } }),
  useDisclosure: () => ({ expanded: () => false, id: () => "activity" }),
  useLimitNotice: () => () => undefined,
  useLocal: () => ({ agent: { color: () => color } }),
  useRoute: () => ({ navigate: () => {} }),
  useTheme: () => ({
    text: {
      base: color,
      feedback: { error: { base: color }, info: { base: color } },
      muted: color,
    },
  }),
});

const setup = renderer =>
  hideActivitySummary.setup({
    app: { version: "2.4.3" },
    data: { session: { message: { list: () => [message] } } },
    renderer,
    ui: { router: { current: () => ({ sessionID: "test", type: "session" }) } },
  });

test("V2.4.3 hides count summaries, move notices, instruction refreshes, and turn footers", async () => {
  const app = await testRender(
    () => (
      <box>
        <Row id="activity">
          <ActivityGroup node={{ label: "4 commands, 7 tools" }} pending={[]} />
        </Row>
        <Row id="move">
          <SessionSwitchMessageV2
            message={{
              location: { directory: "/tmp/worktree" },
              type: "location-switched",
            }}
          />
        </Row>
        <Row id="instructions">
          <SessionNoticeMessageV2
            message={{ description: instructions, type: "system" }}
          />
        </Row>
        <Row id="footer">
          <AssistantFooter message={message} />
        </Row>
        <text>Assistant answer</text>
      </box>
    ),
    { height: 14, width: 100 },
  );
  try {
    await app.renderOnce();
    const baseline = app.captureCharFrame();
    expect(baseline).toContain("4 commands, 7 tools");
    expect(baseline).toContain("Moved to /tmp/worktree");
    expect(baseline).toContain(instructions);
    expect(baseline).toContain("Build · test/test · 2s");

    // Check the wrapper so that the hidden rows leave no margin
    const stop = setup(app.renderer);
    try {
      await app.renderOnce();
      expect(app.captureCharFrame().trim()).toBe("Assistant answer");
      for (const id of ["activity", "move", "instructions", "footer"]) {
        expect(app.renderer.root.findDescendantById(id)?.visible).toBe(false);
      }
    } finally {
      stop();
    }
    await app.renderOnce();
    expect(app.captureCharFrame()).toBe(baseline);
  } finally {
    await app.dispose();
  }
});

test("V2.4.3 keeps lookalike text, other notices, permission prompts, and errors", async () => {
  const app = await testRender(
    () => (
      <box>
        <Row>
          <text>{instructions}</text>
        </Row>
        <Row>
          <SessionNoticeMessageV2
            message={{ description: "Other system notice", type: "system" }}
          />
        </Row>
        <Row>
          <InlineToolRow icon="→" complete={true} pending="">
            Instructions updated
          </InlineToolRow>
        </Row>
        <Row>
          <ActivityGroup
            node={{ label: "2 tools" }}
            pending={[{ partID: "permission" }]}
          />
        </Row>
        <Row>
          <ActivityGroup
            node={{ active: true, label: "Running command…" }}
            pending={[]}
          />
        </Row>
        <Row>
          <AssistantFooter
            message={{ ...message, error: { message: "Request failed" } }}
          />
        </Row>
        <Row>
          <AssistantFooter
            message={{ ...message, error: { message: "Step interrupted" } }}
          />
        </Row>
      </box>
    ),
    { height: 24, width: 100 },
  );
  const stop = setup(app.renderer);
  try {
    await app.renderOnce();
    const text = app.captureCharFrame();
    expect(text).toContain(instructions);
    expect(text).toContain("Other system notice");
    expect(text).toContain("→ Instructions updated");
    expect(text).not.toContain("2 tools");
    expect(text).toContain("Allow this command?");
    expect(text).toContain("Running command…");
    expect(text).toContain("Error: Request failed");
    expect(text).toContain(" · interrupted");
  } finally {
    stop();
    await app.dispose();
  }
});

test("V2.4.3 paints matching user message edges and restores them on cleanup", async () => {
  const app = await testRender(
    () => (
      // Put the message ID on the native row wrapper as `sessionRowID()` does
      <Row id="user">
        <box border={["left"]} borderColor={color}>
          <box
            backgroundColor={color}
            paddingBottom={1}
            paddingLeft={2}
            paddingTop={1}
          >
            <text>User message</text>
          </box>
        </box>
      </Row>
    ),
    { height: 6, width: 50 },
  );
  try {
    await app.renderOnce();
    const baseline = app.captureCharFrame();
    const stop = halfCellPadding.setup({
      app: { version: "2.4.3" },
      data: {
        session: { message: { list: () => [{ id: "user", type: "user" }] } },
      },
      renderer: app.renderer,
      theme: { background: { base: RGBA.fromValues(0, 0, 0, 1) } },
      ui: {
        router: { current: () => ({ sessionID: "test", type: "session" }) },
      },
    });
    try {
      await app.renderOnce();
      expect(app.captureCharFrame()).toContain("▄");
      expect(app.captureCharFrame()).toContain("▀");
      expect(app.captureCharFrame()).toContain("User message");
    } finally {
      stop();
    }
    await app.renderOnce();
    expect(app.captureCharFrame()).toBe(baseline);
  } finally {
    await app.dispose();
  }
});
