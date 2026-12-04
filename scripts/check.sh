#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
mkdir -p .build/checks
run_dir=$(mktemp -d "$PWD/.build/checks/run-XXXXXXXX")
trap 'rm -rf "$run_dir"' EXIT
swiftc -parse-as-library Sources/TopMeeting/Extensions.swift Sources/TopMeeting/FeishuStore.swift Sources/TopMeeting/Feishu.swift Sources/TopMeeting/Corrections.swift Sources/TopMeeting/VoiceRuntime.swift Sources/TopMeeting/Models.swift Sources/TopMeeting/SpeakerSplit.swift Sources/TopMeeting/Gateway.swift Sources/TopMeeting/Board.swift Sources/TopMeeting/DocumentAccounts.swift Sources/TopMeeting/MeetingArchive.swift Sources/TopMeeting/ParticipantDirectory.swift Sources/TopMeeting/RecordingClip.swift Sources/TopMeeting/RecordingStorage.swift Sources/TopMeeting/OverlapReview.swift Sources/TopMeeting/OverlapTranscriber.swift Sources/TopMeeting/Store.swift Sources/TopMeeting/ContinuousSpeech.swift Sources/TopMeeting/SpeechCapture.swift Sources/TopMeeting/AudioDevices.swift Sources/TopMeeting/AudioSamples.swift Tests/TopMeetingTests/RecordingStorageChecks.swift Tests/TopMeetingTests/CoreTests.swift -o "$run_dir/core"
if [[ ${1:-} == --review-recording ]]; then
    "$run_dir/core" "$@"
    exit
fi
python3 scripts/mock-gateway.py "$run_dir/port" &
mock_pid=$!
trap 'kill "$mock_pid" 2>/dev/null || true; rm -rf "$run_dir"' EXIT
for attempt in {1..100}; do
    [[ -s "$run_dir/port" ]] && break
    sleep 0.05
done
[[ -s "$run_dir/port" ]]
TOPMEETING_TEST_GATEWAY_PORT=$(<"$run_dir/port") "$run_dir/core"
