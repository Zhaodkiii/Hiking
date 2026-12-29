import {sleep} from 'k6';
import {config,get,names} from './common.js';
import home from './homepage.js';
import nearby from './nearby.js';
import windowPage,{next} from './map-window.js';
import overview,{world} from './overview.js';
import search from './search.js';
import detail from './route-detail.js';
export function options(profile) {
    const limits = {
        smoke:{vus:1,iterations:8},
        recovery:{vus:2,duration:'90s'},
        baseline:{vus:5,duration:'5m'},
        load:{stages:[10,20,30,0].map(target=>({target,duration:'5m'}))},
        stress:{stages:[10,30,50,80,100,0].map(target=>({target,duration:'5m'}))},
        spike:{stages:[{target:100,duration:'5s'},{target:100,duration:'1m'},{target:0,duration:'30s'}]},
        endurance:{vus:Number(__ENV.SAFE_VUS||3),duration:'2h'}
    };
    const thresholds = {invalid:[{threshold:'rate<0.05',abortOnFail:true,delayAbortEval:'12s'},'rate<0.01'],
        http_req_duration:[{threshold:'p(95)<3000',abortOnFail:true,delayAbortEval:'15s'}]};
    names.forEach((n,i)=>{thresholds[n.replace('-','_')+'_ms']=['p(95)<'+[800,800,800,500,1000,800,800,500][i]];});
    return {...limits[profile],thresholds,summaryTrendStats:['avg','med','p(95)','p(99)','max'],
        systemTags:['name','status','method','scenario','expected_response']};
}
let first, tag;
export default function mixed() {
    if (__ITER===0) sleep((__VU % 5)*0.35);
    const index = __ITER<8 ? __ITER : [0,1,1,2,2,2,2,3,3,4,4,5,5,6,7][Math.floor(Math.random()*15)];
    switch(index) {
    case 0: home(); break;
    case 1: nearby(); break;
    case 2: {
        const result = windowPage(first ? Math.floor(Math.random()*120) : 0);
        if (!first) first=result.data;
        break;
    }
    case 3: tag=overview().etag; break;
    case 4: search(); break;
    case 5: if(first) detail(first.items[0].id); else windowPage(); break;
    case 6: if(first && first.next_cursor) next(first); else windowPage(); break;
    case 7: if(tag) get('revalidate',world,null,tag); else overview(); break;
    }
    sleep(config.pause + Math.random()*0.4);
}
