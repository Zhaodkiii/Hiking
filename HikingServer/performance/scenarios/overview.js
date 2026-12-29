import {get} from './common.js';
export const world='map-window/?west=-180000&east=180000&south=-90000&north=90000';
export default () => get('overview',world,d=>!d.items.length&&!d.destinations.length&&!d.next_cursor &&
    d.clusters.length<=100 && d.clusters.reduce((s,c)=>s+c.routes,0)>0);
