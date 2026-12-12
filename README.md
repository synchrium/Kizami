# Kizami

**A free Gantt chart for Mac and Windows. Change the time scale with the wheel, draw a progress line, and plan with AI.**

[日本語](README.ja.md)

> **Beta.** I use it at work every day and keep improving it. Bug reports and ideas are welcome in [Issues](https://github.com/synchrium/Kizami/issues).
>
> ⬇ **[Download the latest version](https://github.com/synchrium/Kizami/releases/latest)** — Mac and Windows, free. macOS asks you to confirm the first time you open it ([steps below](#install)).

Have you ever built a project schedule in Excel and thought: "Redrawing bars takes forever," "I draw the progress line by hand," or "After every reschedule I lose track of what changed"?
Kizami is a small Gantt chart for exactly that.

<p align="center"><img src="docs/images/main-en.png" width="820" alt="Kizami: a table of tasks, owners, start and end dates, and workdays on the left; colored bars on the right with arrows dropping onto the next bar and a progress line from today"></p>

The name **Kizami** comes from the Japanese *kizami* (刻み), "increments" — the scale of the timeline, which you change with the wheel.

## Features

- **Table and bars** — Type tasks in the table, then drag across empty space to draw a bar. Drag an end to change its length. ⇧Enter (Shift+Enter on Windows) for the next row, Tab to indent (summary rows are calculated for you)
- **Change the scale with the wheel** — ⌘ (Ctrl on Windows) + wheel switches between 1 day, 3 days, 5 days, 1 week, and 1 month
- **Progress line** — Shows what is behind (red) or ahead (blue) as of today, with one button
- **Links** — When a task slips, the tasks after it move by workdays too. You can also keep a gap between them
- **Milestones** — ◆ ▲ ▼ ● ◎ ■ ★ ⚑, filled or hollow
- **Work calendar** — Japanese public holidays (including substitute holidays), your own days off (company, school, …), and working weekends. It is saved in the file, so everyone gets the same workday counts
- **Done, plan, and actual** — A Done checkbox (and a mode that hides done items), a plan field to remember your estimate (colored when the bar gets longer or shorter), and actual workdays
- **Notes list** — All bar memos and sticky notes by date, with search. Click one to jump to it
- **Sticky notes and frames** — Put notes on the chart or draw a box around a range
- **Filters and columns** — Filter by task name or owner. Show, hide, and reorder columns
- **Moving keeps the workdays** <sup>v0.2</sup> — moving a bar never adds or removes workdays because of weekends or days off
- **Drag and drop to open** <sup>v0.2</sup> — drop a `.kizami` file on the window
- **PDF** — The whole chart on a single PDF page
- **Japanese and English, light and dark, accent colors**

### Plan with AI

#### Chat with AI inside the app <sup>v0.2</sup>

With your chart open, ask the AI in the chat panel at the bottom (⌥⌘J on Mac, Ctrl+Alt+J on Windows).

- Ask in plain words: "Move all design tasks 2 days later", "Which tasks are late?"
- When the AI changes something, a bar at the top tells you. A backup is taken first, and ⌘Z (Ctrl+Z) undoes it
- It uses [Claude Code](https://code.claude.com/docs/en/setup) on your computer. No API key needed (a Claude account is required)
- The AI can **only read and edit the open chart, and search the web**. It can't read other files or run commands

> **Using it is your choice.** If you don't send anything from the chat panel, nothing is sent.

<p align="center"><img src="docs/images/chat-ja.png" width="820" alt="Asking in the chat panel to move the circuit design 3 days later: the following bars move too, and a before-and-after table appears (Japanese UI)"></p>

#### Hand the file to an AI

A Kizami file (`.kizami`) is JSON that both people and AI can read.
**Help → Export Guide for AI** writes out a description of the file format. Give it to an AI such as Claude, and you can **have the AI draft a schedule or talk through a reschedule** with you.

- When an AI rewrites the file, Kizami notices right away, reloads it, and **records what changed**
- A **backup** is kept in the `Kizami Backups` folder in your Documents when you open and save (you can change the location in Settings). You can compare with the version before a change as an overlay, or go back to it

### Kizami Pro (coming soon)

**Kizami Pro is in the works.** Set your plan as a baseline and, when dates move, record a plan change with the reason. Overlay earlier versions or alternate between them, and copy the list of changes into Excel.

The free edition can open and edit files made with Pro. **Version data is never lost.**

## Requirements

- **Mac**: macOS 14 Sonoma or later (Apple silicon or Intel)
- **Windows**: Windows 10 or 11 (x64 or Arm64), with the Microsoft Edge WebView2 Runtime (built into Windows 11)

## Install

### Mac

1. Download `Kizami-x.y-mac.zip` from the [Releases page](https://github.com/synchrium/Kizami/releases) (the top one is the latest).
2. Double-click the zip to get `Kizami.app`, and **drag it to the Applications folder in Finder**.

#### The first time you open it

Kizami is free and isn't notarized by Apple (which requires the paid Apple Developer Program),
so macOS asks you to confirm the first time you open it.

1. Double-click Kizami in the Applications folder. If you see **"Kizami" Not Opened**, click **Done**.
   (Don't click Move to Trash.)
2. Open **System Settings → Privacy & Security** and scroll down to **Security**.
3. Next to **"Kizami" was blocked to protect your Mac.**, click **Open Anyway**.
4. When asked **Open "Kizami"?**, click **Open Anyway** and enter your Mac's user name and password.

After that, it opens normally.

### Windows

1. Download `Kizami-x.y-windows-x64.zip` (or `-arm64.zip` for Arm PCs) from the [Releases page](https://github.com/synchrium/Kizami/releases).
2. Right-click the zip → **Extract All**, and put `Kizami.exe` wherever you like (no installation needed).
3. The first time you open it, if you see **"Windows protected your PC"**, click **More info → Run anyway** (Kizami isn't code-signed, because signing certificates are paid).

## Your data

- Kizami doesn't collect any data. **Nothing leaves your computer unless you send it to the AI in the chat panel**
- If you use the chat panel, your messages and the chart contents the AI reads are sent to Anthropic through Claude Code, under the terms of your account
- Charts are saved as `.kizami` files wherever you choose. Backups and chat logs are kept in a `Kizami Backups` folder in your Documents (`Kizami の控え` when the app is in Japanese)

## License

[GNU General Public License v3.0](LICENSE). See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for the third-party software included in the Windows app.

© 2026 synchrium
