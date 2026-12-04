#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
mkdir -p .build/checks
run=$(mktemp -d "$PWD/.build/checks/background-XXXXXX")
trap 'rm -rf "$run"' EXIT
bundle="$run/RecordingQA.app"
mkdir -p "$bundle/Contents/MacOS"
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleExecutable</key><string>RecordingQA</string>
<key>CFBundleIdentifier</key><string>org.topmeeting.qa.background-recording</string>
<key>CFBundleName</key><string>RecordingQA</string>
</dict></plist>
PLIST
python3 - "$run/App.swift" <<'PY'
from pathlib import Path
import sys
app = Path('Sources/TopMeeting/App.swift').read_text()
original = '@StateObject private var store = MeetingStore()'
assert app.count(original) == 1, 'Update the isolated store injection to match the current App scene'
Path(sys.argv[1]).write_text(app.replace(original,'@StateObject private var store = BackgroundRecordingChecks.store()'))
PY
sources=(Sources/TopMeeting/*.swift)
swiftc -parse-as-library ${sources:#Sources/TopMeeting/App.swift} "$run/App.swift" Tests/TopMeetingTests/BackgroundRecordingChecks.swift -o "$bundle/Contents/MacOS/RecordingQA"
peer="$run/FocusPeer.app"
mkdir -p "$peer/Contents/MacOS"
sed -e 's/RecordingQA/FocusPeer/g' -e 's/org.topmeeting.qa.background-recording/org.topmeeting.qa.focus-peer/g' "$bundle/Contents/Info.plist" > "$peer/Contents/Info.plist"
swiftc -parse-as-library Sources/TopMeeting/Localization.swift Sources/TopMeeting/LiveSpeechOverlay.swift Tests/TopMeetingTests/ListeningPanelChecks.swift -o "$peer/Contents/MacOS/FocusPeer"
codesign --force --sign - "$peer" >/dev/null 2>&1
codesign --force --sign - "$bundle" >/dev/null 2>&1
# A silent AppKit exit returns success as well. Require an independent completion
# marker written only after both the persisted recording and transcript agree.
python3 - "$bundle" "$run" <<'PYRUN'
import os, pathlib, signal, subprocess, sys
bundle, run = map(pathlib.Path,sys.argv[1:])
try:
    result = subprocess.run(['open','-F','-W','-n','-a',bundle,'--stdout',run/'stdout','--stderr',run/'stderr'],timeout=45)
except subprocess.TimeoutExpired:
    if (run/'pid').exists():
        pid = int((run/'pid').read_text())
        command = subprocess.run(['ps','-p',str(pid),'-o','comm='],capture_output=True,text=True)
        if str(bundle) in command.stdout:
            os.kill(pid,signal.SIGKILL)
    raise
finally:
    for log in (run/'stdout',run/'stderr'):
        if log.exists():
            print(log.read_text(),end='')
if result.returncode or not (run/'finished').exists():
    sys.exit('FAIL: application exited before background recording verification completed')
PYRUN
