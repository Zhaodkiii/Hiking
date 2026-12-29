set -e
bash compile.sh
xcrun simctl install 4EDE82D6-7A6C-446B-A487-F072FB3EB983 /tmp/HKV4.app
for l in zh en;do bash shots.sh "$l";done
