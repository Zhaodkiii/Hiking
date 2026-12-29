set -e
source begin.sh
sleep 10
xcrun simctl io "$d" recordVideo --codec=h264 --force "/tmp/v-$lang.mov" &
pid=$!
date +%s > ../$lang/marks
function take(){
 echo "$(date +%s) $1" >> ../$lang/marks
 shot $1
 sleep $2
 grab $1
}
take trail 4
take plaza 4
take pan 3
take home 3
take focus 4
take back 1
take solo 3
take place 5
take look 4
take hike 6
take off 13
take map 3
kill -INT $pid
wait $pid
