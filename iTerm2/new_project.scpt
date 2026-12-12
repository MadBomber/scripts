#!/usr/bin/osascript
-- np <project_name> [1|4|7]
--
-- Jumps the three tabs of a project slot to <project_name> with `j`.
-- Slot 4 (tabs 4-6, the default) is the main project and is also saved
-- to ~/.current_project so the morning `9` command reopens it there.
-- Slots 1 (tabs 1-3) and 7 (tabs 7-9) are for personal side projects.

on usage_text()
  return "Usage: np <project_name> [1|4|7]" & linefeed & ¬
    "  Jump tabs 1-3, 4-6 (default) or 7-9 to <project_name>." & linefeed & ¬
    "  Slot 4 also saves the name to ~/.current_project."
end usage_text

on save_current_project(project_name)
  set file_path to (system attribute "HOME") & "/.current_project"
  try
    set file_ref to open for access POSIX file file_path with write permission
    set eof of file_ref to 0
    write project_name to file_ref
    close access file_ref
  on error
    try
      close access POSIX file file_path
    end try
  end try
end save_current_project

on jump_slot(project_name, first_tab)
  tell application "iTerm2"
    tell current window
      repeat with tab_number from first_tab to first_tab + 2
        if (count of tabs) ≥ tab_number then
          tell tab tab_number
            select
            tell current session
              write text "j " & project_name
            end tell
          end tell
        end if
      end repeat
    end tell
  end tell
end jump_slot

on run argv
  if (count of argv) < 1 then return usage_text()
  set project_name to item 1 of argv
  if project_name is in {"-h", "--help"} then return usage_text()

  set first_tab to 4
  if (count of argv) ≥ 2 then
    set slot_arg to item 2 of argv
    if slot_arg is not in {"1", "4", "7"} then return usage_text()
    set first_tab to slot_arg as integer
  end if

  if first_tab is 4 then save_current_project(project_name)
  jump_slot(project_name, first_tab)
end run
