source helpers.sh
shot hike
xcrun simctl launch --terminate-running-process "$d" "$app" $args -plaza-test
sleep 16
shot 1860
sleep 3
grab before
xcrun simctl io "$d" recordVideo --codec=h264 --force "../$lang/raw/share.mov" >/tmp/film4-$lang.log 2>&1 &
pid=$!
sleep 5
shot pick
sleep 5
grab detail
sleep 1
shot quiet
sleep 3
grab info
sleep 6
kill -INT $pid
wait $pid || true
