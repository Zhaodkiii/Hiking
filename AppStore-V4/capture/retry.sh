source helpers.sh
shot roster
xcrun simctl launch --terminate-running-process "$d" "$app" $args -plaza-test
sleep 10
grab roster
shot hike
sleep 8
shot 1850
sleep 5
grab before
shot pick
sleep 6
grab detail
