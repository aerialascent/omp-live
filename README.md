# OMP Live

A little Live Activity in your Mac's menu bar for [omp (oh-my-pi)](https://github.com/can1357/oh-my-pi). A spinner (or the time) while omp works, a number when more than one chat is working, a check mark when it's done, a question mark when it needs you.

![The small pills, the dropdown with model, tokens, subagents, time and chats, and a command you can approve](docs/preview.png)

This is a changed version of [Claude Live](https://github.com/aerialascent/claude-live) by ascent. It watches omp instead of Claude Code. The two have their own names, settings and files, so you can have both.

It's unofficial. It isn't made, endorsed or supported by the makers of omp.

## What you need

- macOS 27.3 or newer
- The full Xcode from the App Store (open it once so it can finish setting up)
- omp, started at least once. Tested with 19.2.1 and 19.8.4

## Install

```sh
git clone https://github.com/aerialascent/omp-live
cd omp-live
./install.sh
```

This builds the app, puts it in `~/Applications`, adds a small extension to omp and starts the app. The first time, its settings window opens. If omp is open, restart it. The pill shows up on your next message.

You build it yourself because there's no paid Apple Developer account behind this, so there is no ready-made download. It's signed only for your own Mac.

## Update

In the `omp-live` folder:

```sh
git pull && ./install.sh
```

Then restart omp.

## Remove

```sh
./install.sh --remove
```

This takes out the app, the extension, its settings and the files it keeps about your chats. Everything else in omp stays as it is.

## What it does

Click the pill for the dropdown. It can show:

- The model and thinking level
- How many tokens omp wrote this turn (a `~` means part of it is still a guess)
- How long this turn has taken
- Running subagents
- Your open chats, and which one needs you

You can answer these from the dropdown. omp shows them too, and whichever you answer first counts:

- Questions with up to six options. If one has more or needs you to type, there's a button that brings up omp instead
- Plans that wait for your OK
- Commands and edits that wait for your OK, if omp asks for those. This works in omp 19.8.4 but not in 19.2.1. Long ones have to be answered in omp, because the pill can't show all of what you'd be allowing

Clicking the pill or the dropdown (not a button or Settings) brings up the app omp runs in, like your terminal or editor. It brings the app forward, not a certain window or tab. If omp runs in tmux or over ssh, it can't tell which app that is, so nothing happens.

It only shows chats you have open in a terminal, not scripts that run omp in the background.

## Settings

Click **Settings** in the dropdown, or open OMP Live from `~/Applications`.

| Tab | What you can change |
| --- | --- |
| Pill | omp's colors or black & white, spinner or time, pulsing logo, how long the check mark stays (10 seconds to 5 minutes, or until your next message) |
| Dropdown | Which lines show: model, effort, tokens, time, subagents, threads |
| Alerts | Answering from the pill (on at first), a sound when omp needs you, a sound when it's done (both off at first) |

## How it works

omp extension → small files on your Mac → the app → the Live Activity.

The installer copies `Extension/omp-live.js` to `~/.omp/agent/extensions`, where omp loads it by itself (set `PI_CODING_AGENT_DIR` when you install if yours is somewhere else). It writes down what each chat is doing. The app watches those files and updates the pill. It starts by itself when it's needed. If you use named omp profiles, copy the extension to `~/.omp/profiles/<name>/agent/extensions` as well.

## Privacy

Everything stays on your Mac. The app and the extension send nothing anywhere and have no tracking. (omp itself talks to your model's provider as it always does.)

They keep small files in `~/Library/Application Support/OMP Live`. For each open chat that's its name or the start of your message, the model and the counts. While omp waits for you, it's also the question and your answers, or the command it wants to run.

It's all in `App/`, `Extension/`, `Shared/` and `Widget/` if you want to check.

## If it doesn't show up

- Make sure Live Activities are turned on: System Settings → Menu Bar → Live Activities (the settings window tells you when they're off)
- Restart omp if it was already open when you installed
- Your menu bar may only have room for one Live Activity. The newest one gets the spot, so music, Claude Live or another app can push the pill out. It takes the spot back on your next message or when omp asks something
- Read the app's log:

```sh
/usr/bin/log show --last 10m --predicate 'subsystem == "dev.ascent.omplive"'
```

## License

Source available. It's free for anyone, at work too. You can change it and share it, as long as you credit ascent, keep it under the same license and share your source. Selling it isn't allowed. The exact terms are in [LICENSE](LICENSE).

## Credit

Claude Live, which this is built on, is made by [ascent](https://github.com/aerialascent).

The logo and its colors are omp's own, drawn again in code. omp is under the MIT License, see [LICENSE-omp-logo](LICENSE-omp-logo).
