# tncode

A Linux desktop app for Claude Code sessions. It reads the transcripts
under `~/.claude/projects` (or `$CLAUDE_CONFIG_DIR/projects`) and shows the
latest prompts of one session, with Claude's replies, and follows the session
as it is written to. The box under the conversation sends a prompt to Claude
as the next one of that session.

- The bar under the header offers the sessions with the latest messages, and
  the project name at the top of the sidebar opens the latest session of
  another project.
- Selecting text in a reply, or clicking two words with Shift held, opens a
  box to comment on it. A reply's comments are copied together, to paste back
  to Claude.
- The sidebar keeps to-do notes for each project, in
  `~/.local/share/tncode/notes.json`.
- The status bar at the bottom of the window shows the git branch of the
  project and how much of the context and of the plan is used.

Run it with:

    (cd sidecar && npm install --omit=optional)
    flutter run -d linux

The first line is needed once. It installs the Claude Agent SDK without the
copy of Claude Code that comes with it: the `claude` on `PATH` is used.

Each release of the SDK is made for one version of Claude Code, which
updates itself. When the two differ, the app says so above the box that a
prompt is typed in, and `tool/sync-sdk` installs the SDK that matches.

## Typing to Claude

Enter sends what is in the box and Shift+Enter starts a new line. The reply
is shown as it is written. A session takes one prompt at a time, and any
number of sessions can be at work at once: the line over the box moves
while Claude is at work in the session that is shown. Every prompt runs in
the `auto` permission mode, in the directory of its session, so two sessions
of one project work on the same files.

- When Claude asks something with its AskUserQuestion tool, the questions
  take the place of the box until they are answered or dismissed.
- A tool call is shown from when Claude starts to write it, as the name of
  its tool, and then says what it is for when Claude has written that. The
  command of a Bash call, or the prompt of a subagent, is shown when the
  call is opened.
- What a subagent does is shown under the tool call that started it.
- After a reply, the empty box shows what Claude expects to be said next. Tab
  or the right arrow puts that in the box.
- A slash at the start of the box opens a menu of the project's slash
  commands and skills, which narrows as the name is typed. Up and Down pick
  one, Tab or Enter puts it in the box, a click does the same, and Escape
  closes the menu. Enter sends a command whose name is typed in full. The
  commands are asked of a Claude Code that is at work in the project, or of
  one that is started for it and is given no prompt.
- `/rewind` is not sent to Claude. It lists the prompts of the session, and
  rewinds the conversation to before the one that is picked, as it does in
  Claude Code. See [Rewinding](#rewinding).
- Escape pressed twice, within a second or so, empties the box, and in an
  empty box does what `/rewind` does.
- What Claude has left running in the background, such as a command or a
  subagent, is said over the box, a line for each.
- While Claude is at work, or has anything running in the background,
  "Interrupt" beside the box stops all of it. The reply ends where it is,
  marked "Interrupted", and the next prompt goes on from there. Claude is
  told of what was stopped in the background, and may say so in a reply of
  its own. No key stops Claude: Escape would be too easy to press by
  accident.
- Ctrl+V, when the clipboard holds an image and no text, attaches the image
  to the prompt. The images attached are shown over the box, each with a
  button that takes it off, and Backspace in an empty box takes off the
  last. They are sent with what is typed, or by themselves. Flutter gives
  only the text of the clipboard, so the image comes from the app's runner,
  `linux/runner/my_application.cc`, as a PNG.
- A session has one Claude Code, which is started for the first prompt
  that is sent to it and takes the prompts that follow. It is given its
  first prompt when its MCP servers have connected, so that Claude has
  their tools from the start. When Claude has been asked for an answer and
  none of it has come for three seconds, how long that has been is said
  under the box.
- Work that Claude leaves running when it has replied, such as a command in
  the background, stays with that Claude Code. When the work is done Claude
  is told so and says what it has to say, with no prompt, and that is shown
  under the last prompt as any reply is.
- The Claude Code of a session is stopped when nothing has been done in the
  session for ten minutes. It is kept while the session is the one on the
  page, and while it has work running in the background. A rewind stops it
  too, with what it has running, and the next prompt starts another. A
  session is taken to be used either here or in Claude Code, and not in
  both at once: its Claude Code here does not learn of what is written to
  the transcript elsewhere.
- A tool that auto mode will not decide on, and so asks permission for, is
  not allowed: there is nothing to ask with yet. A call that was not
  allowed, here or anywhere else, says so under its name.

The prompts go through `sidecar/sidecar.mjs`, which the app runs with the
`node` on `PATH` and which passes messages between the app and the
[Claude Agent SDK](https://code.claude.com/docs/en/agent-sdk/typescript).
The top of that file describes the messages. The app looks for the sidecar
in the directories above its binary, so a build finds the one in this
directory. `TNCODE_SIDECAR` names another.

The page shows one conversation, which is read from two places: the
transcript, and for a prompt sent from here the messages of the SDK, which
come sooner and have the text that is still being written. A message has the
same id in both, and each entry is named by the id of its message, so an
entry is shown once, and keeps its name, and with it its comments and
whether it is open, when the transcript comes to hold it. The app makes up
the id of the prompt's own message and gives it to the SDK.

## Rewinding

`/rewind`, or Escape pressed twice in an empty box, opens a panel in the
place of the box. Up and Down, or J and K, pick a prompt, Enter rewinds to before it, and
Escape closes the panel.

The prompt and everything after it leave the page, and its text is put in
the box to be changed and sent again. Claude knows nothing of what was left
behind when the next prompt is sent. No session is made for it: the next
prompt is written to the same transcript, as following the line before the
prompt rewound to (the SDK's `resumeSessionAt`), so the file branches
there, as it does when Claude Code rewinds, and keeps what was left behind.
Until that prompt is sent nothing is written, so a rewind that is not
followed by a prompt is forgotten when the app is closed.

The files are left as they are: only the conversation is rewound. It cannot
be rewound to before the prompt that a session starts with, since there is
no line to go on from.

A transcript that was rewound, here or in Claude Code, is read without the
prompts that were left behind: a line that follows an older line than the
one before it, with a prompt between the two, leaves what is between them
out.

## The status bar

On the left is the branch that is checked out in the directory of the
project. A click on it opens a menu of the local branches, and picking one
checks it out, with `git switch`. When git will not, as when files that are
changed would be written over, what it said is shown over the bar for a
while. The branch is read again whenever git changes its `HEAD`, so it
follows a checkout made anywhere else. A commit that is checked out by
itself is shown by its short id, and a directory that is in no repository
has no branch.

On the right is how much is used:

- **Context**: how full the context of the session is, as a part of 100.
- **5h** and **Week**: the limits of the Claude plan on five hours of use
  and on a week of it, each as a bar that is filled as far as the limit is
  used.
- **Weekly** and a model's name, such as **Weekly Fable**: the weekly limit
  that the plan has on that model, shown when it is the model in use.

Each says more when the pointer is on it: the tokens in use, the model, how
much of a limit is used as a number, and when the limit starts afresh. They are asked of a Claude Code that is started
for it, resumes the session, is given no prompt and writes nothing to the
session: when a session is opened, when Claude has finished a prompt sent
from here, at most once a minute while the session is written to from
elsewhere, and on a click. Without a plan, as with an API key, the context
is shown alone. The limits come from a method of the SDK that it calls
experimental, so a later SDK may need the sidecar changed.

## Code

| File | What is in it |
|---|---|
| `lib/main.dart` | The app |
| `lib/launch.dart` | The command line, and screenshots |
| `lib/theme.dart` | Colours and text styles |
| `lib/paths.dart` | Where things are kept on disk |
| `lib/sessions.dart` | Reading the transcripts |
| `lib/conversation.dart` | The entries of a conversation, made from its messages |
| `sidecar/sidecar.mjs` | Passes messages between the app and the Claude Agent SDK |
| `lib/sidecar.dart` | Running the sidecar |
| `lib/agent.dart` | Sending a prompt to Claude and holding what comes back |
| `lib/live_turn.dart` | The prompt that was sent and its replies so far, and putting them among those of the transcript |
| `lib/composer.dart` | The box that a prompt is typed in |
| `lib/status_bar.dart` | The bar at the bottom: the branch and how much is used |
| `lib/git.dart` | The branch that is checked out, and checking out another |
| `lib/usage.dart` | How much of the context and of the plan is used, as the SDK says it |
| `lib/commands.dart`, `lib/command_menu.dart` | The slash commands, and the menu that completes one |
| `lib/rewind.dart`, `lib/rewind_panel.dart` | Rewinding a session, and the panel of `/rewind` |
| `lib/questions.dart`, `lib/question_panel.dart` | The questions Claude asks, and answering them |
| `lib/session_controller.dart` | Which session is open and what of it is shown |
| `lib/home_page.dart` | The page: top bar, search, the list of exchanges |
| `lib/entry_widgets.dart` | The messages, tool calls and other entries of an exchange |
| `lib/markdown.dart` | The text of a reply |
| `lib/annotations.dart` | The comments on a reply's text |
| `lib/annotation_highlights.dart`, `lib/annotation_layer.dart` | Highlighting the text that is commented on, and the box to comment in |
| `lib/session_bar.dart`, `lib/project_picker.dart` | Picking a session or a project |
| `lib/notes.dart`, `lib/notes_sidebar.dart`, `lib/note_row.dart` | The to-do notes, their sidebar and a note in it |
