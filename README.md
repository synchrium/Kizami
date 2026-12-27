# Kizami

**Reschedule with a single drag. A free Gantt chart for Mac and Windows.**

[日本語](README.ja.md)

| Your computer | Download (free, no sign-up) |
| --- | --- |
| **Windows** 10 or 11 | ⬇ **[Kizami (most PCs, x64)](https://github.com/synchrium/Kizami/releases/download/v0.3/Kizami-0.3-windows-x64.zip)** / [Arm PCs](https://github.com/synchrium/Kizami/releases/download/v0.3/Kizami-0.3-windows-arm64.zip) |
| **Mac** macOS 14 or later | ⬇ **[Kizami (Apple silicon and Intel)](https://github.com/synchrium/Kizami/releases/download/v0.3/Kizami-0.3-mac.dmg)** |

On Windows there is nothing to install: extract the zip and open it (Windows asks you to confirm the first time). On the Mac, open the dmg and drag Kizami to the Applications folder ([step by step](#install)).

<p align="center"><img src="docs/images/main-en.png" width="820" alt="Kizami: a table of tasks, owners, start and end dates, and workdays on the left; colored bars on the right with arrows dropping onto the next bar and a progress line that bends left for the late circuit design and right for the drivers, which are ahead"></p>

- **Delay one task and the rest follow** — linked tasks move later too, skipping weekends and holidays
- **See what's late at a glance** — late tasks get a red dot, and the progress line is just one button
- **Ready to share** — the whole chart on a single PDF page

Kizami is a small app for anyone who has built a schedule in Excel and thought, "Redrawing bars takes forever," or "After every reschedule I lose track of what changed."

## Features

### Plan

- **Table and bars** — Type tasks in the table, then drag across empty space to draw a bar. Drag an end to change its length. ⇧Enter (Shift+Enter on Windows) for the next row, Tab to indent (summary rows are calculated for you)
- **Links** — When a task slips, the tasks after it move by workdays too. You can also keep a gap between them
- **Moving keeps the workdays** — Moving a bar never adds or removes workdays because of weekends or days off
- **Work calendar** — Japanese public holidays (or none), your own days off (company, school, …), and working weekends. It is saved in the file, so everyone gets the same workday counts
- **Milestones** — ◆ ▲ ▼ ● ◎ ■ ★ ⚑, filled or hollow
- **Change the scale with the wheel** — ⌘ (Ctrl on Windows) + wheel switches between 1 day, 3 days, 5 days, 1 week, and 1 month

### Track

- **Progress line** — Bends left from today for tasks that are behind (red dot) and right for tasks that are ahead (blue dot), with one button
- **Done, plan, and actual** — A Done checkbox (and a mode that hides done items), a plan field to remember your estimate (colored when the bar gets longer or shorter), and actual workdays
- **Notes list** — All bar memos and sticky notes by date, with search. Click one to jump to it
- **Filters and columns** — Filter by task name or owner. Show, hide, and reorder columns

### Share

- **PDF** — The whole chart on a single PDF page
- **Sticky notes and frames** — Put notes on the chart or draw a box around a range
- **Drag and drop to open** — Drop a `.kizami` file on the window. The same file works on Mac and Windows
- **Japanese and English, light and dark, accent colors**

> **Beta.** I use it at work every day and keep improving it. Bug reports and ideas are welcome in [Issues](https://github.com/synchrium/Kizami/issues).

## Plan with AI (optional)

With your chart open, ask in the chat panel at the bottom (⌥⌘J on Mac, Ctrl+Alt+J on Windows): "Move all design tasks 2 days later", "Which tasks are late?"

<p align="center"><img src="docs/images/chat-ja.png" width="820" alt="Asking in the chat panel to move the circuit design 3 days later: the following bars move too, and a before-and-after table appears (Japanese UI)"></p>

- **If you don't send anything, nothing leaves your computer.** Using it is your choice
- The AI can **only read and edit the open chart, and search the web**. It can't read other files or run commands
- A backup is taken before each change, and ⌘Z (Ctrl+Z) undoes it
- It uses [Claude Code](https://code.claude.com/docs/en/setup) on your computer. No API key needed (a Claude account is required)

**You can also hand the file to an AI.** A `.kizami` file is JSON that both people and AI can read. Give it to an AI together with the guide from **Help → Export Guide for AI**, and it can draft a schedule for you. When an AI rewrites the file, Kizami reloads it and **records what changed**.

## Backups

A backup is kept in the `Kizami Backups` folder in your Documents when you open and save (you can change the location in Settings). You can compare with an earlier version as an overlay, or go back to it.

## Requirements

- **Mac**: macOS 14 Sonoma or later (Apple silicon or Intel)
- **Windows**: Windows 10 or 11 (x64 or Arm64), with the Microsoft Edge WebView2 Runtime (built into Windows 11)

## Install

### Mac

1. Download `Kizami-x.y-mac.dmg` from the [Releases page](https://github.com/synchrium/Kizami/releases) (the top one is the latest).
2. Double-click the dmg file to open it.
3. **Drag `Kizami` onto the `Applications` folder on the right.**
4. Click ⏏ next to "Kizami" in the Finder sidebar to eject it. You can then delete the dmg file.

Since v0.3, Kizami is **notarized** by Apple (automatically checked for malicious software). The first time you open it, macOS may ask you to confirm an app downloaded from the internet. Click **Open**.

To update, quit Kizami, drag the new version the same way, and click **Replace**.

### Windows

1. Download `Kizami-x.y-windows-x64.zip` (or `-arm64.zip` for Arm PCs) from the [Releases page](https://github.com/synchrium/Kizami/releases).
2. Right-click the zip → **Extract All**, and put `Kizami.exe` wherever you like (no installation needed).
3. The first time you open it, if you see **"Windows protected your PC"**, click **More info → Run anyway** (Kizami isn't code-signed, because signing certificates are paid).

## Kizami Pro (coming soon)

**Kizami Pro is in the works.** Set your plan as a baseline and, when dates move, record a plan change with the reason. Overlay earlier versions or alternate between them, and copy the list of changes into Excel.

The free edition can open and edit files made with Pro. **Version data is never lost.**

## Your data

- Kizami doesn't collect any data. **Nothing leaves your computer unless you send it to the AI in the chat panel**
- If you use the chat panel, your messages and the chart contents the AI reads are sent to Anthropic through Claude Code, under the terms of your account
- Charts are saved as `.kizami` files wherever you choose. Backups and chat logs are kept in a `Kizami Backups` folder in your Documents (`Kizami の控え` when the app is in Japanese)

## License

[GNU General Public License v3.0](LICENSE). See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for the third-party software included in the Windows app.

© 2026 synchrium
