#!/bin/bash
# Launches the suite, and when no test starts reports where it is stuck.
D=/tmp/diag; mkdir -p $D
flutter test -v --reporter expanded integration_test/all_tests.dart -d "$UDID" > $D/flutter.log 2>&1 &
pid=$!
built=0
while kill -0 $pid 2>/dev/null; do
  sleep 5
  if [ $built = 0 ] && grep -q "Xcode build done" $D/flutter.log; then built=$(date +%s); echo "built at $(date -u +%T)"; fi
  if grep -Eq '\+[2-9]: ' $D/flutter.log; then
    echo "RESULT ok: tests run $(( $(date +%s) - built ))s after the build"
    grep -nE "simctl launch|log stream|Waiting for VM|VM Service URL|Connecting to vm|\+[0-9]+: " $D/flutter.log | cut -c1-260 | head -30
    kill $pid; exit 0
  fi
  if [ $built != 0 ] && [ $(( $(date +%s) - built )) -gt 420 ]; then
    echo "RESULT hang"
    echo "--- flutter"; grep -nE "simctl launch|log stream|Waiting for VM|VM Service URL|Connecting to vm|\+[0-9]+: " $D/flutter.log | cut -c1-260
    tail -40 $D/flutter.log | cut -c1-400
    echo "--- ps"; ps -axo pid,ppid,lstart,command | grep -E "simctl|Runner.app|log stream" | grep -v grep | cut -c1-300 | tee $D/ps.txt
    app=$(pgrep -f 'Runner.app/Runner' | head -1)
    echo "--- app pid $app"; [ -n "$app" ] && { lsof -nP -p $app -iTCP -a; sample $app 3 -file $D/sample.txt >/dev/null 2>&1; }
    xcrun simctl io "$UDID" screenshot $D/screen.png
    echo "--- device log"
    xcrun simctl spawn "$UDID" log show --last 12m --style compact --predicate 'process == "Runner"' > $D/device.log 2>&1
    grep -n "VM Service" $D/device.log | cut -c1-300; wc -l $D/device.log; head -5 $D/device.log | cut -c1-250; tail -15 $D/device.log | cut -c1-300
    id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' build/ios/iphonesimulator/Runner.app/Info.plist)
    echo "--- relaunch $id"
    xcrun simctl launch --terminate-running-process "$UDID" "$id" --enable-dart-profiling --enable-checked-mode --verify-entry-points
    for i in $(seq 24); do sleep 5; grep -Eq '\+[1-9]: ' $D/flutter.log && break; done
    grep -nE "VM Service URL|Connecting to vm|\+[0-9]+: " $D/flutter.log | cut -c1-260 | tail
    kill $pid; exit 1
  fi
done
echo "RESULT flutter exited"; tail -60 $D/flutter.log | cut -c1-300; exit 1
