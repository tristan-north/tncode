// Passes messages between the tncode app and the Claude Agent SDK. It holds
// no state of the conversation and decides nothing: the app says what to
// send, and everything the SDK says comes back as it is.
//
// A session has one Claude Code, which is started for the first prompt that
// is sent to it and then stays, and takes the prompts that follow. So the
// work that Claude leaves running when it ends its turn, such as a command
// in the background, belongs to the Claude Code that is asked next, and what
// Claude says when that work is done, which no prompt asked for, comes back
// too. The app says when a Claude Code is to stop.
//
// Each line of stdin and of stdout is one JSON object. Logs go to stderr.
//
// From the app:
//   {type: "send", prompt, text, images, cwd, session, fresh, resumeAt}
//       Send `text` as the next prompt of the session with id `session`,
//       with `cwd` as the working directory. It goes to the Claude Code of
//       the session, and one is started when there is none. When `fresh` is
//       true, which it need not be given as otherwise, the session is a new
//       one that gets `session`, a UUID that the app makes up, as its id.
//       `images`, which may be left out, are sent with it: each
//       is {mediaType, data}, with the file in base64 as `data`. `text` may
//       be empty when there are images.
//       `prompt` is a UUID that the app makes up. It becomes the
//       id of the prompt's message in the transcript of the session.
//       `resumeAt`, which may be left out, is the id of a line in the
//       transcript of the session. The conversation then goes on from that
//       line, and what came after it is left behind: a rewind. The Claude
//       Code of the session, if there is one, is stopped for it, and
//       another started.
//       A prompt that is sent while Claude is at work is taken into that
//       work by Claude Code, so the app does not send one then.
//   {type: "interrupt", session}
//       Stop what Claude is doing in the session. Its Claude Code stays.
//   {type: "stopTask", session, task}
//       Stop the work with the id `task` that Claude has left running in
//       the background of the session, as its "background_tasks_changed"
//       messages name it.
//   {type: "close", session, now}
//       Stop the Claude Code of the session, and with it the work that it
//       has left running. It is let finish what it is writing, unless `now`
//       is true. The next prompt starts another.
//   {type: "reply", request, result}
//       The answer to an "ask": a PermissionResult of the SDK.
//   {type: "commands", cwd}
//       Ask for the slash commands that Claude Code has in `cwd`. Nothing is
//       sent to Claude for it.
//   {type: "usage", cwd, session}
//       Ask how full the context of the session with id `session` is, and
//       how much of the plan's limits is used. Nothing is sent to Claude for
//       it, and nothing is written to the session.
//
// To the app:
//   {type: "ready", claude, claudeVersion, sdkMadeFor}
//       Once, with the path of the claude in use, its version, and the
//       version of Claude Code that the SDK here was made for. Either
//       version is null when it could not be found out.
//   {type: "fatal", message}       Cannot start. The sidecar then exits.
//   {type: "message", session, message}
//       A message of the SDK (an SDKMessage) from the Claude Code of the
//       session, unchanged.
//   {type: "ask", session, request, tool, input}
//       The SDK asks whether `tool` may be used with `input` (its canUseTool).
//       AskUserQuestion comes this way. Answer with a "reply".
//   {type: "commands", cwd, commands}
//       The slash commands in `cwd` (the SlashCommands of the SDK,
//       unchanged), or null when they could not be found out.
//   {type: "usage", session, context, usage, settings}
//       `context` is what the SDK's getContextUsage says of the session,
//       `usage` what its usage method says, which has the plan's limits as
//       `rate_limits`, and `settings` what its getSettings says, which has
//       the model and effort in `applied`. All are unchanged, and any is
//       null when it could not be found out.
//   {type: "settings", session, settings}
//       What the SDK's getSettings says for the Claude Code of the session,
//       unchanged, when it has started.
//   {type: "error", session, message}
//       The SDK threw. A "closed" follows.
//   {type: "closed", session}
//       The Claude Code of the session has stopped, and has no more
//       messages.
//
// The sidecar exits when its stdin closes, which is when the app has gone.

import { execFileSync } from 'node:child_process';
import { accessSync, constants, readFileSync, statSync } from 'node:fs';
import { delimiter, dirname, join } from 'node:path';
import { createInterface } from 'node:readline';
import { fileURLToPath } from 'node:url';

const emit = (message) => process.stdout.write(JSON.stringify(message) + '\n');
const log = (...args) => console.error('sidecar:', ...args);
// Nothing but emit may write to stdout.
console.log = console.info = console.debug = console.error;

function fatal(message) {
  emit({ type: 'fatal', message });
  process.exit(1);
}

/** The absolute path of the first `claude` on PATH, or null. */
function findClaude() {
  for (const dir of (process.env.PATH ?? '').split(delimiter)) {
    if (!dir) continue;
    const path = join(dir, 'claude');
    try {
      accessSync(path, constants.X_OK);
      if (statSync(path).isFile()) return path;
    } catch {
      // Not here.
    }
  }
  return null;
}

const claude = findClaude();
if (!claude) {
  fatal('There is no claude on PATH. Install Claude Code, or add it to PATH.');
}

/** What every Claude Code that is started here is started with. */
const baseOptions = {
  pathToClaudeCodeExecutable: claude,
  systemPrompt: { type: 'preset', preset: 'claude_code' },
  stderr: (data) => process.stderr.write(data),
};

const here = dirname(fileURLToPath(import.meta.url));

/** The version that `claude --version` prints, or null. */
function claudeVersion() {
  try {
    const printed = execFileSync(claude, ['--version'], {
      encoding: 'utf8',
      timeout: 10000,
    });
    return printed.match(/\d+\.\d+\.\d+/)?.[0] ?? null;
  } catch {
    return null;
  }
}

/** The version of Claude Code that the SDK says it was made for, or null. */
function sdkMadeFor() {
  try {
    const manifest = join(
      here,
      'node_modules/@anthropic-ai/claude-agent-sdk/package.json',
    );
    return JSON.parse(readFileSync(manifest, 'utf8')).claudeCodeVersion ?? null;
  } catch {
    return null;
  }
}

let query;
try {
  ({ query } = await import('@anthropic-ai/claude-agent-sdk'));
} catch (error) {
  fatal(
    `The Claude Agent SDK could not be loaded (${error.message}). ` +
      `Run "npm install --omit=optional" in ${here}.`,
  );
}

/** The queries under way. */
const queries = new Set();

/** What each "ask" that is not answered yet is resolved with, by request. */
const asks = new Map();
let lastRequest = 0;

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

/**
 * Waits until the MCP servers of the query that `running` returns have
 * connected, or have had long enough.
 *
 * Claude Code connects them while it goes on, and does not wait for them. A
 * prompt that is sent at once reaches Claude without their tools, among them
 * those of the claude.ai connectors. The servers are not listed from the
 * start, so none listed is waited on for a while too.
 */
async function mcpServersConnected(running) {
  const listedBy = 2000;
  const connectedBy = 10000;
  const start = Date.now();
  for (;;) {
    // The first wait also lets query() return the query asked of here.
    await sleep(100);
    const waited = Date.now() - start;
    let servers;
    try {
      servers = await running().mcpServerStatus();
    } catch (error) {
      return log('could not ask for the MCP servers:', error?.message ?? error);
    }
    const connecting = servers.filter((server) => server.status === 'pending');
    if (servers.length === 0 ? waited >= listedBy : connecting.length === 0) return;
    if (waited >= connectedBy) {
      const names = connecting.map((server) => server.name).join(', ');
      return log('sent the prompt before these MCP servers connected:', names);
    }
  }
}

/**
 * The Claude Code of each session that has one, by the session's id: its
 * `query`, the `push` that gives it a prompt, the `interrupt` that stops what
 * Claude is doing, the `end` that lets it stop when it has no more to say,
 * whether it is `closing`, and `ended`, which resolves when it has stopped.
 */
const live = new Map();

/** The message that gives Claude the prompt of a "send". */
function promptMessage({ prompt, text, images = [] }) {
  // The text comes first, where the app expects it to be.
  const content =
    images.length === 0
      ? text
      : [
          ...(text ? [{ type: 'text', text }] : []),
          ...images.map(({ mediaType, data }) => ({
            type: 'image',
            source: { type: 'base64', media_type: mediaType, data },
          })),
        ];
  // The prompt is given as a message, where plain text would do, for it to
  // have the id that the app gave it.
  return {
    type: 'user',
    uuid: prompt,
    message: { role: 'user', content },
    parent_tool_use_id: null,
  };
}

/** Stops the Claude Code `running`, and resolves when it has stopped. */
function close(running, now) {
  running.closing = true;
  if (now) running.query.close();
  running.end();
  return running.ended;
}

async function send(request) {
  const { session, resumeAt } = request;
  let running = live.get(session);
  // A rewind is what a Claude Code is started with, and one that is
  // stopping takes no more.
  if (running && (running.closing || resumeAt)) {
    await close(running, Boolean(resumeAt));
    // Another prompt may have started one meanwhile.
    running = live.get(session);
  }
  if (running) return running.push(promptMessage(request));
  start(request);
}

/** Starts the Claude Code of a session, and gives it its first prompt. */
function start(request) {
  const { cwd, session, fresh, resumeAt } = request;

  // The prompts that Claude Code has not taken yet, and what is called when
  // another comes or there will be no more.
  const waiting = [promptMessage(request)];
  let wake = () => {};
  let ending = false;
  let given = false;
  let ended;
  const running = {
    query: null,
    cwd,
    closing: false,
    interrupt() {
      // Claude Code cannot stop work on a prompt that it has not been given
      // yet, and would be given it afterwards. So it is stopped itself.
      return given ? running.query.interrupt() : close(running, true);
    },
    push(message) {
      waiting.push(message);
      wake();
    },
    end() {
      ending = true;
      wake();
    },
    ended: new Promise((resolve) => (ended = resolve)),
  };
  live.set(session, running);

  // The input of Claude Code stays open while this has not returned, and
  // Claude Code stays for as long.
  async function* messages() {
    // The first prompt is given when the MCP servers are there.
    await mcpServersConnected(() => running.query);
    given = true;
    for (;;) {
      while (waiting.length > 0) yield waiting.shift();
      if (ending) return;
      await new Promise((resolve) => (wake = resolve));
    }
  }

  const canUseTool = (tool, input, { signal }) =>
    new Promise((resolve) => {
      const request = ++lastRequest;
      asks.set(request, resolve);
      signal.addEventListener('abort', () => {
        if (asks.delete(request)) {
          resolve({ behavior: 'deny', message: 'The request was cancelled.' });
        }
      });
      emit({ type: 'ask', session, request, tool, input });
    });

  (async () => {
    try {
      running.query = query({
        prompt: messages(),
        options: {
          cwd,
          // The SDK takes an id for a new session or a session to go on with,
          // and not both.
          ...(fresh
            ? { sessionId: session }
            : { resume: session, resumeSessionAt: resumeAt ?? undefined }),
          ...baseOptions,
          permissionMode: 'auto',
          includePartialMessages: true,
          promptSuggestions: true,
          canUseTool,
        },
      });
      queries.add(running.query);
      // The SDK does not declare this method, so it may be gone from a later
      // version. The prompt is sent all the same.
      Promise.resolve(running.query.getSettings?.())
        .then((settings) => {
          if (settings) emit({ type: 'settings', session, settings });
        })
        .catch((error) =>
          log('could not ask for the settings:', error?.message ?? error),
        );
      for await (const message of running.query) {
        emit({ type: 'message', session, message });
      }
    } catch (error) {
      log(error);
      // A Claude Code that was stopped, or that had a turn end badly, as an
      // interrupted one does, says that it failed when it stops.
      if (!running.closing) {
        emit({ type: 'error', session, message: String(error?.message ?? error) });
      }
    } finally {
      queries.delete(running.query);
      if (live.get(session) === running) live.delete(session);
      running.end();
      emit({ type: 'closed', session });
      ended();
    }
  })();
}

function interrupt({ session }) {
  Promise.resolve(live.get(session)?.interrupt()).catch((error) =>
    log('could not interrupt:', error?.message ?? error),
  );
}

/**
 * Starts a Claude Code with `options` that is given no prompt, and returns
 * what `ask` returns when it is called with the query. Returns null when
 * that fails.
 */
async function askClaudeCode(options, ask) {
  let stop;
  const stopped = new Promise((resolve) => (stop = resolve));
  // A prompt that does not come keeps Claude Code waiting for it.
  async function* noPrompt() {
    await stopped;
  }

  let running;
  try {
    running = query({
      prompt: noPrompt(),
      options: {
        ...baseOptions,
        ...options,
      },
    });
    queries.add(running);
    return await ask(running);
  } catch (error) {
    log('could not ask Claude Code:', error?.message ?? error);
    return null;
  } finally {
    running?.close();
    queries.delete(running);
    stop();
  }
}

function stopTask({ session, task }) {
  Promise.resolve(live.get(session)?.query?.stopTask(task)).catch((error) =>
    log('could not stop the task:', error?.message ?? error),
  );
}

/**
 * Returns what `ask` returns when it is called with the query of `running`,
 * a Claude Code that is there already. Returns null when there is none, or
 * that fails.
 */
async function askLive(running, ask) {
  if (!running?.query || running.closing) return null;
  try {
    return await ask(running.query);
  } catch (error) {
    log('could not ask the Claude Code that is there:', error?.message ?? error);
    return null;
  }
}

/**
 * Finds out the slash commands in `cwd`, of a Claude Code that is at work
 * there if there is one.
 */
async function commands({ cwd }) {
  const found =
    (await askLive(
      [...live.values()].find((running) => running.cwd === cwd),
      (running) => running.supportedCommands(),
    )) ??
    (await askClaudeCode({ cwd }, (running) => running.supportedCommands()));
  emit({ type: 'commands', cwd, commands: found });
}

/**
 * Finds out how full the context of `session` is and how much of the plan's
 * limits is used.
 */
async function usage({ cwd, session }) {
  const orNull = (asked) =>
    asked.catch((error) => {
      log('could not ask for the usage:', error?.message ?? error);
      return null;
    });
  const ask = async (running) => {
    // The three are asked at once, so that Claude Code runs no longer than
    // the slowest of them takes.
    const [context, usage, settings] = await Promise.all([
      // The summary is made from what the session holds. The whole of it
      // would have Claude count the tokens.
      orNull(running.getContextUsage({ detail: 'summary' })),
      // The SDK says that this method will change. Without the behaviours,
      // which are not shown, no transcripts are read for it.
      orNull(
        running.usage_EXPERIMENTAL_MAY_CHANGE_DO_NOT_RELY_ON_THIS_API_YET({
          skipBehaviors: true,
        }),
      ),
      // The SDK does not declare this method, so it may be gone from a
      // later version.
      orNull(Promise.resolve(running.getSettings?.() ?? null)),
    ]);
    return { context, usage, settings };
  };
  const found =
    // The Claude Code of the session knows, when there is one.
    (await askLive(live.get(session), ask)) ??
    (await askClaudeCode(
      // A session that is resumed is written to when Claude Code stops,
      // unless it is told to keep nothing.
      { cwd, resume: session, persistSession: false },
      ask,
    ));
  emit({
    type: 'usage',
    session,
    context: found?.context ?? null,
    usage: found?.usage ?? null,
    settings: found?.settings ?? null,
  });
}

function reply({ request, result }) {
  const resolve = asks.get(request);
  if (!resolve) return log('reply to unknown request', request);
  asks.delete(request);
  resolve(result);
}

function shutDown() {
  for (const running of queries) running.close();
  process.exit(0);
}

const lines = createInterface({ input: process.stdin });
lines.on('line', (line) => {
  let request;
  try {
    request = JSON.parse(line);
  } catch {
    return log('not JSON:', line);
  }
  if (request?.type === 'send') send(request);
  else if (request?.type === 'interrupt') interrupt(request);
  else if (request?.type === 'stopTask') stopTask(request);
  else if (request?.type === 'close') {
    const running = live.get(request.session);
    if (running) close(running, request.now === true);
  }
  else if (request?.type === 'reply') reply(request);
  else if (request?.type === 'commands') commands(request);
  else if (request?.type === 'usage') usage(request);
  else log('unknown request:', line);
});
lines.on('close', shutDown);
process.on('SIGTERM', shutDown);
process.on('SIGINT', shutDown);

emit({
  type: 'ready',
  claude,
  claudeVersion: claudeVersion(),
  sdkMadeFor: sdkMadeFor(),
});
