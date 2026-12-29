import {get,page} from './common.js';
export default () => get('search','routes/?q='+encodeURIComponent('苏州')+'&limit=20',d=>page(d)&&d.items.length);
