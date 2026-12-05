# Notes for agents

## Taking a headless screenshot

To check a UI change, build the app and run it through `tool/screenshot`
with the `--screenshot` flag, then read the PNG. Nothing appears on the
user's screen.

```
flutter build linux --debug
tool/screenshot --screenshot=/path/to/out.png --session=latest
```

The script starts an X display that is not shown anywhere (Xvfb), runs the
app on it and passes its arguments on. The app loads, waits until the view
has settled, writes the picture and exits. A run takes about 2 seconds.

| Flag | Effect |
|---|---|
| `--screenshot=<file.png>` | Write a picture of the app to the file, then exit |
| `--session=<id>` or `latest` | Show only that session's prompts; the start of an id is enough |
| `--project=<name>` | Open at the latest session of that project, named by its directory, such as `tncode`, instead of the session with the latest message |
| `--new` | Open at a new session of the project that would be opened at, with no prompt yet |
| `--notes=<file>` | Keep the notes of the sidebar in this file instead of `~/.local/share/tncode/notes.json`. Give a file in a temporary directory when adding or changing notes, so that the user's own are left alone. The file need not exist |
| `--top` | Open at the oldest prompt shown instead of the latest |
| `--size=<W>x<H>` | Size of the picture, default 1540x880 |
| `--wait=<seconds>` | Take the picture this long after loading, to see a change to the sessions get picked up |

Things to know:

- The picture is laid out at `--size` whatever size the window is, so a tall
  size such as `--size=1000x3000` shows more prompts in one picture.
- Exit status 1 means the app could not show what was asked for: no session
  matched, a file could not be read, or loading took more than 5 seconds.
  Status 64 means an argument was not understood. The reason is on stderr.
- The pointer is ignored in screenshot mode, so nothing is drawn hovered.
- The app reads the real sessions in `~/.claude/projects`, so `latest` is
  usually the session of the agent taking the screenshot.
- The sidecar that sends prompts to Claude is not started for a screenshot.
  So the status bar shows the branch and not how much is used, which comes
  through the sidecar. `tool/drive` shows both.
- To show a conversation that no real session has, write a transcript of
  your own to `<dir>/projects/<any name>/<id>.jsonl` and run the script with
  `CLAUDE_CONFIG_DIR=<dir>`. Write each line without spaces after its colons
  and commas (`json.dumps(line, separators=(',', ':'))`): the session list
  finds lines by `"type":"user"` and the like, and skips a file that has
  none.
- Xvfb renders in software and Mesa warns about DRI3 on stderr. That is
  expected.
- Xvfb comes from the Fedora package `xorg-x11-server-Xvfb`. Do not use
  `xvfb-run` in place of the script: it sleeps for three seconds before it
  starts the app.
- `TNCODE_BUILD=release tool/screenshot …` runs the release build, which
  takes under 1 second, but building it is slower than building debug, so
  debug is quicker when the code has just changed.
- Running the app's binary with the same flags and no script also works, but
  a window flashes on the user's desktop.

The flags are parsed in `lib/launch.dart`. To reach a state they do not cover,
add a flag there.

## Driving the app with a fake mouse and keyboard

A screenshot shows how the app opens. To check something that only happens
after input, such as selecting text, typing in a box or pressing a button,
run the app through `tool/drive`. It also runs on an X display that is not
shown anywhere.

```
flutter build linux --debug
tool/drive --top <<'END'
shot /path/to/before.png
xdotool mousemove 324 797 mousedown 1 mousemove 600 800 mousemove 936 817 mouseup 1
xdotool type 'Too much detail here'
shot /path/to/typing.png
xdotool key Return
xdotool mousemove 1115 30 click 1
shot /path/to/after.png
END
```

The arguments are the app's flags from the table above, except
`--screenshot`, which would make the app exit. Standard input is a bash
script. It runs once the app's window is up and the sessions are on the
page, and the app is stopped when it ends.

In the script:

- `xdotool` sends the input. `DISPLAY` is already set to the hidden display.
- Each `xdotool` command is followed by a wait of 0.3 seconds, because the
  app acts on input a frame or more after it arrives. So put steps that
  depend on each other in separate commands: a click that opens a box on one
  line, the typing into it on the next. Within one command nothing waits,
  which is what a drag needs.
- `shot <file.png>` writes a picture of the window.
- `record <file.mp4> <seconds>` starts a recording of the window and lets
  the script go on. The app is not stopped until the recording is done.
- The window is 1540x880 at the top left of the display, so a position in a
  picture from `shot` is the position to give `xdotool mousemove`.

How to work:

1. Run once with only a `shot`, and read the picture to find the positions
   of what you want to click or select.
2. Run again with the input, and a `shot` after each step you want to see.

### Seeing something that moves

A picture does not show an animation, or a row that jumps when another
comes. Record the window while it happens, then look at the frames:

```
tool/drive --session=<id> <<'END'
record /tmp/run.mp4 10
xdotool mousemove 1064 605 click 1
END
tool/drive changes /tmp/run.mp4
tool/drive frames /tmp/run.mp4 2.0 0.6 /tmp/frames.png 1000:500:110:260
```

- `changes <file.mp4>` prints the times, in seconds from the start of the
  recording, at which the picture changed. Something that moves all the
  time, such as the lights that show that Claude is at work, makes every
  frame a change.
- `frames <file.mp4> <from> <seconds> <file.png>` writes 18 frames of that
  part of the recording side by side in one picture, from the top left to
  the bottom right, each at a third of its size. A fifth argument,
  `W:H:X:Y`, shows only that part of each frame, at its full size.
- Both can be run in the script or, as above, after the app has stopped.
- A recording is 30 frames a second, so an animation of 360 ms is 11 frames.
  To see more of its steps, make it slower for the run: give its duration
  ten times the length, build, record, and set it back.
- To have rows come while the app is watched without sending a prompt, run
  the app with `CLAUDE_CONFIG_DIR` on a transcript of your own, as described
  for screenshots, and add lines to the file from the script. The app shows
  them about half a second later.

Things to know:

- To check the branch menu of the status bar, do not switch branches in a
  repository that is in use. Make a repository in a temporary directory and
  a transcript whose lines have it as their `cwd`, as described for
  screenshots, and run with `CLAUDE_CONFIG_DIR`.
- Each run starts the app afresh, so a script has to do every step from the
  start. Nothing carries over from the last run.
- The page shows real sessions, which change, among them the session of the
  agent doing the driving. Positions found in one run can be wrong in a
  later one. Use `--top`, which opens at the oldest prompt shown, or
  `--session=<id>` with a session that is finished, and take the positions
  from a picture made a moment before.
- If input seems to be lost, it probably arrived too early: the start of
  typed text goes missing when the box does not have the keyboard yet, and a
  click does nothing when its button is not there yet. Add a `sleep`.
- To drag, give a `mousemove` or two between `mousedown 1` and `mouseup 1`,
  as in the example. A selection needs the pointer to move while the button
  is down.
- There is no window manager on the display. The script gives the window the
  keyboard itself, so key presses arrive, but anything that depends on a
  window manager, such as maximizing, does not happen.
- To read the clipboard after a copy, there is no `xclip`. Run this in the
  script:
  `python3 -c "import gi; gi.require_version('Gtk','3.0'); from gi.repository import Gtk, Gdk; print(Gtk.Clipboard.get(Gdk.SELECTION_CLIPBOARD).wait_for_text())"`
- The script starts when the sessions are on the page, which the app says
  by making the file that its `--ready=<file>` flag names. What comes
  through the sidecar, such as how much is used and the slash commands, can
  come later: add a `sleep` before a `shot` that is to show it.
- What the app and its sidecar print is thrown away, unless `TNCODE_LOG`
  names a file to keep it in.
- The box that a prompt to Claude is typed in has the keyboard when the app
  opens, so `xdotool type` without a click types there, and
  `xdotool key Return` then sends it. That is a real prompt to a real
  session: it costs what a prompt costs and stays in the session. To check
  the box, open a session made for the purpose with `--session=<id>`, one
  whose directory nothing of value is in.
- Widget tests cannot send a prompt. `test/agent_test.dart` shows how to
  stand in for the sidecar and say what the SDK would.
- `xdotool` and `ffmpeg`, which `shot` and `record` use, must be installed. `Xvfb` is
  needed as for screenshots.
- Widget tests in `test/` are quicker for checking logic, but they do not
  show focus problems: `tester.enterText` gives the field the keyboard
  itself. A box that failed to take the keyboard passed its tests and was
  only caught by driving the app.
