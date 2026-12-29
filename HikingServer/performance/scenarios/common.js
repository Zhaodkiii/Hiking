import http from 'k6/http';
import {check} from 'k6';
import {Rate, Trend, Counter} from 'k6/metrics';
export const config = __ENV.TARGET === 'fixture'
    ? {base:'http://127.0.0.1:'+Number(__ENV.FIXTURE_PORT),pause:1.5}
    : JSON.parse(open('../config/' + __ENV.TARGET + '.json'));
if (!config.base || (config.base.includes('hiking.dreamwhale.top') &&
    (__ENV.TARGET !== 'production' || !__ENV.MONITORED || !['smoke','recovery','baseline'].includes(__ENV.PROFILE)))) {
    throw Error('Use run.sh and configure a dedicated target');
}
export const names = ['homepage','nearby','map-window','overview','search','route-detail','page2','revalidate'];
const durations = {}, failures = new Rate('invalid'), limited = new Counter('status_503');
for (const n of names) durations[n] = new Trend(n.replace('-', '_')+'_ms', true);
export function get(name,path,valid,etag) {
    const response = http.get(config.base+'/api/v1/hiking/'+path, {
        headers: etag ? {'If-None-Match':etag} : {}, tags:{name}, redirects:0, timeout:'5s'
    });
    durations[name].add(response.timings.duration);
    limited.add(Number(response.status === 503));
    let data, ok = false;
    try {
        if (etag) ok = response.status === 304 && !response.body;
        else if (response.status === 200) {
            const body = response.json();
            data = body.data;
            ok = body.code === 0 && !!valid(data);
        }
    } catch (_) {}
    failures.add(!ok);
    check(response, {[name+' business contract']:()=>ok});
    return {data:ok ? data : null, etag:response.headers.Etag};
}
export const page = d => Array.isArray(d.items) && d.items.length <= 20;
export const box = 'map-window/?west=120000&east=120800&south=31000&north=31700';
