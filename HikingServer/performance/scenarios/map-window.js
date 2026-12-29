import {get,page,box} from './common.js';
export default (shift=0) => get('map-window',shift ?
    'map-window/?west='+(120000+shift)+'&east='+(120800+shift)+'&south=31000&north=31700':box,
    d=>page(d)&&Array.isArray(d.destinations)&&d.items.length);
export function next(first) {
    const seen = new Set(first.items.map(i=>i.id));
    return get('page2',box+'&cursor='+encodeURIComponent(first.next_cursor),
        d=>page(d)&&d.items.length&&d.items.every(i=>!seen.has(i.id)));
}
