export const IM = 'hiking/map-chat/'
export const PINE = '#0D614A'
export const BLUE = '#007AFF'
export const MUTED = '#808287'
export const PAPER = '#F6F4EA'
export const CARD = '#FFFCF4'
export type Navigate = (route: string, id: string) => void

export function encode<T extends Object>(fields:T):string {
  return JSON.stringify(fields)
}
export function errorLabel(e: Error): string {
  const msg = e.message ?? ''
  if (msg.includes('FORMAL_ACCOUNT')) return '请使用已绑定的账号登录'
  if (msg.includes('REVOKED')) return '会话权限已变更'
  if (msg.includes('RATE_LIMITED')) return '操作太频繁，请稍后重试'
  if (msg.includes('REVISION')) return '内容已更新，请重新加载'
  if (msg.includes('IM_DISABLED')) return '聊天服务暂未启用'
  return msg || '暂时无法连接，请重试'
}
export function two(n: number): string {
  return n.toString().padStart(2, '0')
}
export function clock(d: Date, padded: boolean = true): string {
  return (padded ? two(d.getHours()) : d.getHours().toString()) + ':' + two(d.getMinutes())
}
export function calendarDay(d: Date): string {
  return d.getFullYear() + '年' + (d.getMonth() + 1) + '月' + d.getDate() + '日'
}
export function dateTime(s: string = ''): string {
  const d = new Date(s)
  if (!Number.isFinite(d.getTime())) return ''
  return calendarDay(d) + ' ' + clock(d, false)
}
export function stamp(s: string, now: Date = new Date()): string {
  const d = new Date(s)
  if (!Number.isFinite(d.getTime())) return ''
  const days = (Date.UTC(now.getFullYear(), now.getMonth(), now.getDate()) -
    Date.UTC(d.getFullYear(), d.getMonth(), d.getDate())) / 86400000
  if (days === 0) return clock(d)
  if (days === 1) return '昨天'
  if (days > 1 && days < 7) return '周' + '日一二三四五六'.charAt(d.getDay())
  return (d.getFullYear() === now.getFullYear() ? '' : d.getFullYear() + '/') + (d.getMonth() + 1) + '/' + d.getDate()
}
interface Style { style: number }
export interface Person {
  id: string
  name: string
  avatar_url?: string
  avatar_look?: Style
  display_name?: string
}
export interface Thread {
  room_id: string
  type: string
  title: string
  preview: string
  latest_at: string
  unread: number
  kind?: string
  avatar_url?: string
  avatar_look?: Style
  cover_url?: string
  team_ended?: boolean
  pinned?: boolean
  muted?: boolean
  followed?: boolean
  revision: number
  pending?: number
}
export interface Threads {
  items: Thread[]
  next_cursor?: string
  request_unread: number
  badge: number
}
export interface Services {
  plan?: Thread
  outing?: Thread
}
interface Peer {
  author?: Person
  remaining?: number
}
interface TeamRef {
  plan_id: string
}
interface Limits { photos_per_send:number }
export interface Room {
  limits?: Limits
  room_id: string
  type: string
  title: string
  peer?: Peer
  team?: TeamRef
  visibility_revision: number
  capabilities: string[]
  actions?: string[]
  destination_id?: string
  followed?: boolean
}
export interface Attachment {
  media_id: string
  visibility: string
}
interface SharedResource {
  title?:string
  name?:string
  destination_id?:string
  route_id?:string
  plan_id?:string
}
interface SharedCard {summary:string}
interface Pin {
  label: string
}
interface Excerpt {
  excerpt: string
}
export interface Reaction {
  key: string
  mine: boolean
  count: number
}
export interface Message {
  id: string
  room_id: string
  published_at: string
  publish_seq: string
  kind: string
  body?: string
  author?: Person
  identity?: string
  mine: boolean
  reply_to?: Excerpt
  pin?: Pin
  resource?:SharedResource
  card?:SharedCard
  reactions?: Reaction[]
  attachments?: Attachment[]
  presentation?: string
}
export interface Messages {
  next_cursor?: string
  watermark: string
  unread_count: number
  first_unread_id?: string
  visibility_revision: number
  items: Message[]
}
export function grouped(a: Message, b: Message, unread: string): boolean {
  if (b.id === unread || a.mine !== b.mine || (!b.mine && (!a.author || a.author.id !== b.author?.id))) return false
  if ((a.identity || 'unknown') !== (b.identity || 'unknown')) return false
  const kinds = ['system', 'withdrawn', 'revoked']
  if (kinds.includes(a.kind) || kinds.includes(b.kind)) return false
  const start = new Date(a.published_at)
  const end = new Date(b.published_at)
  return start.toDateString() === end.toDateString() && Math.abs(end.getTime() - start.getTime()) <= 120000
}
export interface Meeting {
  address?: string
  instructions?: string
  emergency_guidance?: string
  lat?: number | null
  lon?: number | null
}
export interface Plan {
  id: string
  title: string
  timezone: string
  role: string
  visibility: string
  lifecycle: string
  application_status?: string
  home_attention?: string
  join_state: string
  revision: number
  itinerary_revision: number
  allowed_actions: string[]
  destination_name: string
  destination_id: string
  route_id: string
  route_title: string
  route_version_id: string
  meeting?: Meeting
  starts_at: string
  ends_eta: string
  signup_ends_at: string
  meet_at: string
  min_people: number
  max_people: number
  intro?: string
  public_meet_area?: string
  requirements?: string
  equipment?: string
  transport_note?: string
  cancellation_note?: string
  cancel_reason?: string
  cost_low_minor?: number
  cost_high_minor?: number
  currency?: string
}
export interface Plans {
  items: Plan[]
  next_cursor?: string
}
export interface Team {
  role?: string
  room_id: string
  members: Person[]
  plan_id: string
  code?: string
  title: string
  status: string
  starts_at: string
  leader_name?: string
  route_title?: string
  public_meet_area?: string
}
// Use the destination's calendar day even when the phone is in a different time zone.
// My Plans uses departure, while Teams highlights the earlier meeting time.
export function planDeparture(p: Plan): string {
  return planLocalTime(p.starts_at || p.meet_at, p.timezone)
}

export function planLocalTime(value: string, zone: string): string {
  const date = new Date(value)
  if (!Number.isFinite(date.getTime())) return ''
  try {
    const day = new Intl.DateTimeFormat('zh-CN', { timeZone:zone,year:'numeric',month:'long',day:'numeric' }).format(date)
    const time = new Intl.DateTimeFormat('en-GB', { timeZone:zone,hour:'2-digit',minute:'2-digit',hourCycle:'h23' }).format(date)
    return day + ' ' + time.replace(/^0/, '')
  } catch (_) {
    return calendarDay(date)+' '+clock(date,false)
  }
}

export function teamTime(p: Plan, showDay: boolean): string {
  const date = new Date(p.meet_at || p.starts_at)
  if (!Number.isFinite(date.getTime())) return ''
  try {
    if (showDay) {
      return new Intl.DateTimeFormat('zh-CN', { timeZone:p.timezone, month:'long', day:'numeric', weekday:'long' })
        .format(date).replace(/\s*星期/, ' 星期')
    }
    return new Intl.DateTimeFormat('en-GB', { timeZone:p.timezone, hour:'2-digit', minute:'2-digit', hourCycle:'h23' })
      .format(date).replace(/^0/, '')
  } catch (_) {
    if (!showDay) return clock(date, false)
    return (date.getMonth()+1)+'月'+date.getDate()+'日 星期'+'日一二三四五六'.charAt(date.getDay())
  }
}
export function teamAttention(p: Plan): string {
  if (p.application_status === 'pending') return '报名待审核'
  if (p.application_status === 'reconfirm' || p.home_attention === 'route_unavailable') return '行程有变更'
  return ''
}
export function canConfirmTeam(p: Plan): boolean {
  return !teamAttention(p) && p.role === 'organizer' && p.lifecycle === 'scheduled' && p.allowed_actions.includes('confirm')
}
export function teamAction(p: Plan): string {
  if (canConfirmTeam(p)) return '确认成行'
  if (p.application_status === 'pending') return '查看申请'
  if (teamAttention(p)) return '查看变更'
  return '查看计划'
}
export function teamSummary(p: Plan): string {
  if (p.application_status === 'pending') return '待审核'
  if (p.application_status === 'reconfirm') return '待确认'
  if (p.home_attention === 'route_unavailable') return '线路变更'
  if (p.application_status === 'accepted') return '已加入'
  return p.role === 'organizer' ? '我发起的' : ''
}
export function upcoming(rows: Plan[], now: number, selected: string = ''): Plan[] {
  const sorted = rows.filter((p: Plan) => p.visibility !== 'private' &&
    ['scheduled', 'confirmed'].includes(p.lifecycle) &&
    (!p.ends_eta || Date.parse(p.ends_eta) > now) &&
    (p.role === 'organizer' || ['accepted', 'pending', 'reconfirm'].includes(p.application_status ?? '')))
    .sort((a: Plan, b: Plan) => rank(a) - rank(b) ||
      Date.parse(a.meet_at || a.starts_at) - Date.parse(b.meet_at || b.starts_at))
  const index = selected ? sorted.findIndex((item: Plan) => item.id === selected) : -1
  if (index > 0) sorted.unshift(sorted.splice(index, 1)[0])
  return sorted
}
function rank(p: Plan): number {
  if (p.application_status === 'pending') return 3
  return p.application_status === 'reconfirm' || p.home_attention === 'route_unavailable' ? 1 : 2
}
export function statusText(p: Plan): string {
  if (p.lifecycle === 'draft') return '草稿'
  if (p.lifecycle === 'confirmed') return '已成行'
  if (p.lifecycle === 'cancelled') return '已取消'
  if (p.application_status === 'pending') return '申请待审核'
  if (p.application_status === 'reconfirm') return '待确认新安排'
  if (p.join_state === 'open') return p.visibility === 'invite' ? '邀请招募中' : '公开招募中'
  return p.lifecycle === 'scheduled' ? '等待成行' : '已结束'
}

// The socket uses the configured API origin. Accept only the backend's fixed mount.
export function socketURL(origin:string, serverPath:string):string {
  const base=origin.replace(/\/api\/v1\/?$/, '').replace(/\/$/, '')
  const path='/ws/v1/hiking/map-chat/'
  const mount=base.replace(/^https?:\/\/[^/]+/,'')
  if (!/^https?:\/\/[^@/?#]+(\/[^?#]*)?$/.test(base) || (serverPath!==path && serverPath!==mount+path)) return ''
  return base.replace(/^http/,'ws')+path
}

// Mirrors ChatSendQueue.swift. The API permits up to nine images in an unrestricted room.
export function photoLimit(room:Room|undefined):number {
  return room?.capabilities.includes('image') ? Math.max(1,Math.min(9,room.limits?.photos_per_send || 1)) : 0
}
export function photoLayout(count:number,grouped:boolean):string {
  if (count < 2) return ''
  return grouped ? (count === 4 ? 'grid' : 'stack') : 'rows'
}

export function draftLines(value:string):number {
  return value.split(/\r\n|[\r\n\u2028\u2029]/).length
}
export function replaceDraft(value:string,start:number,end:number,addition:string):string {
  const first = Math.max(0,Math.min(start,end,value.length))
  const last = Math.min(value.length,Math.max(first,start,end))
  return value.slice(0,first)+addition+value.slice(last)
}
// Count common composed emoji as a single display unit. Django's Unicode grapheme check
// is authoritative for scripts with more complex combinations.
export function draftLength(value:string):number {
  let count = 0
  let joined = false
  let flag = false
  for (const char of Array.from(value)) {
    const cp = char.codePointAt(0) || 0
    if (cp === 0x200d) { joined = true; continue }
    if (cp === 0xfe0f || cp === 0xfe0e || cp === 0x20e3 ||
      (cp >= 0x1f3fb && cp <= 0x1f3ff) || (cp>=0x300 && cp<=0x36f)) continue
    if (cp>=0x1f1e6 && cp<=0x1f1ff) {
      if (!flag) count++
      flag = !flag
    } else {
      flag = false
      if (!joined) count++
    }
    joined = false
  }
  return count
}

export function allowedMessage(value:string):boolean {
  if (value.includes('\0') || draftLines(value)>8 || draftLength(value)>500) return false
  let bytes = 0
  for (const s of Array.from(value)) {
    const cp = s.codePointAt(0) || 0
    bytes += cp<=0x7f ? 1 : cp<=0x7ff ? 2 : cp<=0xffff ? 3 : 4
    if (bytes>8192) return false
  }
  return true
}
