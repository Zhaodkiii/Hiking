set -e
src=$(mktemp -d /tmp/OnTrailV4.XXXXXX)
echo "$src" >/tmp/v4src
cp -R ../../../../HikingApp "$src/"
ln -s "$PWD/../../../../参考资料" "$src/参考资料"
ln -s "$PWD/../../../../data" "$src/data"
cd "$src/HikingApp"
python3 - <<'PY'
from pathlib import Path
p=Path('HikingAppClient/Features/MapChat/Presentation/Map/LiveHikeInspector.swift')
s=p.read_text().replace('guard !Task.isCancelled else { return }','''guard !Task.isCancelled else { return }
        if let person,api.baseURL.host == "studio.example.invalid" {
            let points=try! JSONDecoder().decode([[Double]].self,from:Data(contentsOf:Bundle.main.url(forResource:"path",withExtension:"json")!))
            let line=points.prefix(133).map { CLLocationCoordinate2D(latitude:$0[0],longitude:$0[1]) }
            let en=ProcessInfo.processInfo.arguments.contains("-english")
            let id=UUID()
            var elapsed=0
            while !Task.isCancelled {
                result = LiveHikeResponse(available:true,activity:id,updated:Date().timeIntervalSince1970,summary:.init(status:"recording",distance:5380+Double(elapsed),ascent:342,altitude:24,seconds:5852+elapsed,count:133,photos:0,route:en ? "MacLehose Trail 2":"麦理浩径第 2 段",reference:nil),track:.init(url:api.baseURL,sha:"sample",size:0),markers:nil)
                if elapsed==0 { draw(HikingCoordinates.project([line])) }
                try? await Task.sleep(for:.seconds(5));elapsed+=5
            }
            return
        }''',1)
p.write_text(s)
p=Path('HikingAppClient/Features/HikePlanning/Presentation/Outings/OutingRoster.swift')
s=p.read_text().replace('private func load() async {','''private func load() async {
        if api.baseURL.host == "studio.example.invalid" {
            let en=ProcessInfo.processInfo.arguments.contains("-english")
            let titles=en ? ["Sunrise at High Island","Sai Wan Photo Walk","Long Ke to Ham Tin","First coastal hike"]:["万宜水库看日出","西湾海岸摄影队","浪茄到咸田湾","第一次走麦径"]
            let rows=titles.enumerated().map{ i,title in
                OutingData.Listing(id:String(i),title:title,departure:["05:30","07:10","08:00","09:30"][i],routeTitle:en ? "MacLehose Trail 2":"麦理浩径第 2 段",visibility:"public",day:OutingClock.wire.string(from:day),area:en ? "East Dam":"万宜水库东坝",routeId:"v",size:[3,4,2,5][i],capacity:[6,5,4,8][i],member:false,pending:false)
            }
            data=OutingData(days:[OutingDay(day:OutingClock.wire.string(from:day),count:14,teams:4,singles:0,faces:nil,mine:false)],teams:rows,people:[],routes:[.init(id:"v",title:en ? "MacLehose Trail 2":"麦理浩径第 2 段")])
            return
        }''')
p.write_text(s)
PY
xcodebuild -project HikingApp.xcodeproj -scheme HikingApp -derivedDataPath /tmp/OnTrailV4build -configuration Debug -destination 'platform=iOS Simulator,id=4EDE82D6-7A6C-446B-A487-F072FB3EB983' -jobs 6 CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO DEBUG_INFORMATION_FORMAT=dwarf SWIFT_SERIALIZE_DEBUGGING_OPTIONS=NO build
