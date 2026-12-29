source helpers.sh
shot 1970
sleep 2
grab main
xcrun simctl io "$d" recordVideo --codec=h264 --force "../$lang/raw/live.mov" >/tmp/hk3-$lang.log 2>&1 &
pid=$!
sleep 4
grab flow
sleep 2
shot 2910
sleep 3
grab wide
sleep 2
shot 1850
sleep 3
grab near
sleep 2
grab end
sleep 3
kill -INT $pid
wait $pid || true
shot trail
sleep 4
grab trail
shot profile
sleep 5
grab profile
