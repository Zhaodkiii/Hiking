set -e
bash compile.sh
while pgrep -f '^bash retry.sh' >/dev/null;do sleep 2;done
xcrun simctl install 4EDE82D6-7A6C-446B-A487-F072FB3EB983 /tmp/HKV4.app
bash film.sh en
source helpers.sh en
shot close
sleep 1
shot place
sleep 6
grab place
shot photo
sleep 7
grab photo
bash film.sh zh
