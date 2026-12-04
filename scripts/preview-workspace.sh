#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
mkdir -p .build/ui-preview
python3 - <<'PY'
from pathlib import Path
s=Path('Sources/TopMeeting/App.swift').read_text()
a=s.index('@main struct TopMeetingApp:'); b=s.index('struct Workspace:',a)
Path('.build/ui-preview/Workspace.swift').write_text(s[:a]+s[b:])
PY
sources=(Sources/TopMeeting/*.swift)
sources=(${sources:#Sources/TopMeeting/App.swift})
if [[ "${2:-}" == "integrated-header" ]]; then
  bundle="$PWD/.build/ui-preview/HeaderChecks.app"
  mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
  cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>HeaderChecks</string>
  <key>CFBundleIdentifier</key><string>org.topmeeting.qa.workspace-header</string>
  <key>CFBundleName</key><string>TopMeeting Header QA</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
  cp apps/windows/src/logo.png "$bundle/Contents/Resources/fixture-logo.png"
  swiftc -parse-as-library "${sources[@]}" .build/ui-preview/Workspace.swift Tests/TopMeetingTests/IntegratedWindowChecks.swift -o "$bundle/Contents/MacOS/HeaderChecks"
  codesign --force --sign - "$bundle" >/dev/null 2>&1
  sessionDir=$(mktemp -d "$PWD/.build/ui-preview/header-run.XXXXXX")
  swift Tests/TopMeetingTests/HeaderPointer.swift "$sessionDir" &
  pointerPID=$!
  trap 'kill "$pointerPID" 2>/dev/null || true' EXIT
  open -n -W -a "$bundle" --env "TOPMEETING_HEADER_OUTPUT=${1:A}" --env "TOPMEETING_POINTER_DIR=$sessionDir" \
    --stdout "$sessionDir/output.log" --stderr "$sessionDir/errors.log"
  cat "$sessionDir/output.log" "$sessionDir/errors.log"
  rg -q '^PASS: native traffic lights' "$sessionDir/output.log"
  wait "$pointerPID"
  exit
fi
swiftc -parse-as-library "${sources[@]}" .build/ui-preview/Workspace.swift Tests/TopMeetingTests/ReadingWorkspaceChecks.swift Tests/TopMeetingTests/LibraryWorkspaceChecks.swift Tests/TopMeetingTests/AgentNotesChecks.swift Tests/TopMeetingTests/SilverWorkspaceChecks.swift Tests/TopMeetingTests/WorkspacePreview.swift -o .build/ui-preview/render
.build/ui-preview/render "$@"
