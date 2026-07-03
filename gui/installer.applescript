-- installer.applescript — friendly GUI front-end for claude-clone.sh
--
-- Compiled into "Claude Cloner.app" by gui/build-gui.sh, which also copies
-- claude-clone.sh into the app's Resources so the GUI is fully self-contained.
-- The GUI just collects a name + color and calls the shell script; all the real
-- work (clone, re-identify, wrap, re-sign) still lives in claude-clone.sh.

-- ── locate claude-clone.sh ────────────────────────────────────────────────────
-- Prefer the copy bundled in this app's Resources; fall back to a sibling file
-- so the script also works when run from source with `osascript`.
set scriptPath to ""
try
	set scriptPath to POSIX path of (path to resource "claude-clone.sh")
end try
if scriptPath is "" then
	try
		set myFolder to POSIX path of ((path to me as text) & "::")
		set scriptPath to myFolder & "claude-clone.sh"
	end try
end if
if scriptPath is "" or (do shell script "test -f " & quoted form of scriptPath & " && echo yes || echo no") is "no" then
	display alert "Setup file missing" message "claude-clone.sh could not be found next to this app. Re-download the project and try again." as critical
	return
end if

-- ── preflight: is Claude Desktop installed? ───────────────────────────────────
if (do shell script "test -d /Applications/Claude.app && echo yes || echo no") is "no" then
	display alert "Claude Desktop isn't installed" message "This tool clones your existing Claude app. Install Claude Desktop from claude.ai/download first, then run this again." buttons {"OK"} default button "OK" as critical
	return
end if

-- ── welcome ───────────────────────────────────────────────────────────────────
display dialog "This creates a second, independent copy of Claude — with its own name, icon, and login — so you can stay signed into two accounts at once (for example personal and work)." & return & return & "Your original Claude app is not changed." buttons {"Quit", "Get Started"} default button "Get Started" with title "Claude Cloner" with icon note
if the button returned of the result is "Quit" then return

-- ── 1. name ───────────────────────────────────────────────────────────────────
set theName to text returned of (display dialog "Name for the new Claude app:" & return & "(This is how it appears in the Dock and Spotlight.)" default answer "Claude Work" with title "Claude Cloner" buttons {"Cancel", "Next"} default button "Next")
if theName is "" then
	display alert "A name is required." as warning
	return
end if

-- ── 2. color / icon ───────────────────────────────────────────────────────────
-- A recolored icon makes the two apps instantly distinguishable in the Dock.
set colorMenu to {"Blue", "Green", "Purple", "Red", "Teal", "Cyan", "Indigo", "Magenta", "Pink", "Yellow", "Random", "None (keep Claude orange)", "Choose a custom icon…"}
set colorPick to (choose from list colorMenu with title "Claude Cloner" with prompt "Pick an icon color for “" & theName & "”:" default items {"Blue"} without multiple selections allowed and empty selection allowed)
if colorPick is false then return
set colorChoice to item 1 of colorPick

set extraArgs to ""
if colorChoice is "Choose a custom icon…" then
	set iconFile to (choose file with prompt "Choose a .icns icon file:" of type {"icns"})
	set extraArgs to " --icon " & quoted form of (POSIX path of iconFile)
else if colorChoice is not "None (keep Claude orange)" then
	set colorToken to do shell script "echo " & quoted form of colorChoice & " | tr '[:upper:]' '[:lower:]'"
	set extraArgs to " --color " & quoted form of colorToken
end if

-- ── 3. confirm + run ──────────────────────────────────────────────────────────
display dialog "Ready to create “" & theName & "”." & return & return & "This takes about 20–60 seconds while the app is copied and re-signed. Please wait for the confirmation — it may look like nothing is happening." buttons {"Cancel", "Create"} default button "Create" with title "Claude Cloner" with icon note

set baseCmd to "/bin/bash " & quoted form of scriptPath & " --name " & quoted form of theName & extraArgs

on runClone(cmd)
	try
		do shell script cmd
		return "OK"
	on error errMsg
		return errMsg
	end try
end runClone

set result1 to my runClone(baseCmd)

-- If a copy with this name already exists, offer to replace it (--update).
if result1 is not "OK" and result1 contains "already exists" then
	display dialog "An app named “" & theName & "” already exists." & return & return & "Replace it with a fresh copy? (Your login and settings for it stay in place.)" buttons {"Cancel", "Replace"} default button "Replace" with title "Claude Cloner" with icon caution
	set result1 to my runClone(baseCmd & " --update")
end if

-- ── 4. result ─────────────────────────────────────────────────────────────────
if result1 is "OK" then
	display dialog "Done! “" & theName & "” is ready." & return & return & "Open it, then sign in with your other Claude account." buttons {"Later", "Open Now"} default button "Open Now" with title "Claude Cloner" with icon note
	if the button returned of the result is "Open Now" then
		do shell script "open " & quoted form of ("/Applications/" & theName & ".app")
	end if
else
	display alert "Something went wrong" message result1 as critical
end if
