#!/usr/bin/env python3
"""tab_marker.py: high-contrast iTerm2 tab titles that follow the active tab.

Usage: tab_marker.py [--once]
  (no args)  run forever; started at login by ~/Library/LaunchAgents/local.tab_marker.plist
  --once     relabel every tab one time and exit
  -h/--help  show this message

Every tab keeps a black background (any tab-color fill is turned off).
A tab whose working directory is inside a project gets the project name
in the project's bright color; other tabs keep their normal title.
The active tab is drawn in bold with a leading arrow, and the marker
moves as you switch tabs.

Python, not Ruby, because iTerm2's API ships only as a Python package.
"""

import asyncio
import html
import os
import sys

import iterm2

HOME = os.path.expanduser("~")
GIT_REPOS = os.path.join(HOME, "sandbox", "git_repos")
PERSONAL_ROOT = os.path.join(GIT_REPOS, "madbomber", "projects")

PERSONAL_COLORS = {
    "sqa_project": "#ffd700",            # yellow
    "robot_lab_project": "#00e5ff",      # cyan
    "smart_message_project": "#00e676",  # green
    "htm_project": "#ff40ff",            # magenta
}
CUSTOMER_COLOR = "#ff8c00"               # orange, ~9:1 on black
DEFAULT_COLOR = "#ffffff"
ARROW = "▶ "                        # ▶
POLL_SECONDS = 1.0
NO_FILL = ("Use Tab Color", "Use Tab Color (Dark)", "Use Tab Color (Light)")


def short_name(project_dir):
    """sqa_project -> SQA, robot_lab_project -> ROBOT LAB."""
    name = project_dir[: -len("_project")] if project_dir.endswith("_project") else project_dir
    return name.replace("_", " ").replace("-", " ").upper()


def project_label(path):
    """Return (label, color) for a path inside a project, else None.

    ~/sandbox/git_repos/madbomber/projects/<p>/...  -> personal project <p>
    ~/sandbox/git_repos/<owner>/<p>/...              -> customer project, labelled OWNER · P
    """
    if not path:
        return None
    if path == PERSONAL_ROOT or path.startswith(PERSONAL_ROOT + os.sep):
        parts = os.path.relpath(path, PERSONAL_ROOT).split(os.sep)
        project = parts[0]
        if project in (".", "") or not project.endswith("_project"):
            return None
        return short_name(project), PERSONAL_COLORS.get(project, DEFAULT_COLOR)
    if path.startswith(GIT_REPOS + os.sep):
        parts = os.path.relpath(path, GIT_REPOS).split(os.sep)
        if len(parts) < 2 or parts[0] == "madbomber":
            return None
        owner, project = parts[0], parts[1]
        return f"{owner.upper()} · {short_name(project)}", CUSTOMER_COLOR
    return None


def title_markup(label, color, plain_title, active):
    """HTML tab title, or "" to fall back to iTerm2's own title."""
    if label is None and not active:
        return ""
    text = html.escape(label if label is not None else (plain_title or ""), quote=False)
    if label is not None:
        text = f"<font color={color}>{text}</font>"
    return f"<b>{ARROW}{text}</b>" if active else text


async def apply(app, cache, filled):
    """Relabel every tab whose computed title changed since the last pass."""
    for window in app.terminal_windows:
        active_tab = window.current_tab
        for tab in window.tabs:
            session = tab.current_session
            if session is None:
                continue
            if session.session_id not in filled:
                change = iterm2.LocalWriteOnlyProfile()
                for key in NO_FILL:
                    change._simple_set(key, False)
                await session.async_set_profile_properties(change)
                filled.add(session.session_id)
            labelled = project_label(await session.async_get_variable("path"))
            label, color = labelled if labelled else (None, None)
            plain = (await session.async_get_variable("processTitle")
                     or await session.async_get_variable("terminalIconName"))
            markup = title_markup(label, color, plain, tab is active_tab)
            if cache.get(tab.tab_id) != markup:
                await tab.async_set_title(markup)
                cache[tab.tab_id] = markup


async def watch_focus(connection, app, cache, filled):
    async with iterm2.FocusMonitor(connection) as monitor:
        while True:
            await monitor.async_get_next_update()
            await apply(app, cache, filled)


async def main(connection):
    app = await iterm2.async_get_app(connection)
    cache, filled = {}, set()
    await apply(app, cache, filled)
    if "--once" in sys.argv:
        return
    asyncio.ensure_future(watch_focus(connection, app, cache, filled))
    while True:
        await asyncio.sleep(POLL_SECONDS)
        await apply(app, cache, filled)


if __name__ == "__main__":
    if any(arg in ("-h", "--help") for arg in sys.argv[1:]):
        sys.stdout.write(__doc__)
        sys.exit(0)
    iterm2.run_forever(main) if "--once" not in sys.argv else iterm2.run_until_complete(main)
