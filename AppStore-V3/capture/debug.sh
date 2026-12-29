set -e
bash compile.sh
xcrun simctl install 4EDE82D6-7A6C-446B-A487-F072FB3EB983 /tmp/HKV3.app
bash console.sh zh
