import mixed, {options as profile} from '../scenarios/mixed.js';
const users = Number(__ENV.FIXTURE_VUS);
if (__ENV.TARGET !== 'fixture' || ![1,5,10,20,30].includes(users)) throw Error('use datasets/mysql.sh --http');
export const options = {...profile('smoke'),scenarios: {
    fixed:{executor:'per-vu-iterations',vus:users,iterations:8,maxDuration:'75s'}
}};
delete options.vus;
delete options.iterations;
export default mixed;
