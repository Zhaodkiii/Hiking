import {get} from './common.js';
export default id => get('route-detail','routes/'+id+'/',d=>d.id===id && d.version_id);
