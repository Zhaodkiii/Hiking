import {get} from './common.js';
export default () => get('homepage','regions/',d=>d.items.length>0);
