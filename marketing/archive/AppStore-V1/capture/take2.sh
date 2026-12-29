set -e
source begin.sh
sleep 9
shot plaza
sleep 3
xcrun simctl io "$d" recordVideo --codec=h264 --force "/tmp/f-$lang.mov" &
pid=$!
date +%s > ../$lang/cuts
function take(){
 echo "$(date +%s) $1" >> ../$lang/cuts
 shot $1
 sleep $2
 grab $1
}
sleep 2
take focus 5
take back 1
take hike 3
take wide 4
take near 4
take off 13
kill -INT $pid
wait $pid
