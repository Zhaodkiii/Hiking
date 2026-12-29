import {get,page} from './common.js';
export default () => get('nearby','routes/nearby/?lon=120.5&lat=31.3&radius_m=20000&limit=20',d=>page(d)&&d.items.length);
