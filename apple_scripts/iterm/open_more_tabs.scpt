# open_more_tabs.scpt

tell application "iTerm2"
  # say "Open them your self"
  # brew install jump
  # directory jump with fuzzy match using the j bash function
  # See: ~/.bashrc__jump

  # Read the current project from ~/.current_project
  set current_project_file to (POSIX path of (path to home folder)) & ".current_project"
  set current_project to do shell script "cat " & quoted form of current_project_file & " | tr -d '\\n'"

  # Tabs 1-3 and 7-9 are slots for personal projects (np <name> 1|7).
  # Tabs 4-6 hold ~/.current_project. Redis and PostgreSQL are not opened
  # here: they run as LaunchAgents (local.redis, local.postgresql18).
  set my_jump_commands to {"echo 2", "echo 3", "j " & current_project, "j " & current_project, "j " & current_project, "j experiments", "echo 8", "echo 9"}

  repeat with my_command in my_jump_commands
    tell current window
      create tab with default profile
      tell current session of current tab
        write text my_command
      end tell
    end tell
  end repeat
end tell
