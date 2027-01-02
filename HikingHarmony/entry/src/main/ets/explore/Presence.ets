import { common, abilityAccessCtrl } from '@kit.AbilityKit'
import { geoLocationManager } from '@kit.LocationKit'
import { api } from '../core/Api'
import { IM, uuid } from '../social/Common'
import { Boundary, Place, Point, contains } from './Models'
import { boundaryFor } from './Offline'

interface Lease {
  session_id: string
  interval_seconds: number
  generation: number
}
interface Start {
  client_session_id: string
  takeover: boolean
  policy_version: number
  boundary_revision: number
  room_id?: string
}
interface Fix {
  generation: number
  seq: string
  sampled_at: string
  boundary_revision: number
  accuracy_band: string
  point?: Point
  area_key?: string
}

// One foreground-only lease, never restored from disk. Nonces invalidate work already awaiting GPS or HTTP.
export class Presence {
  private epoch: number = 0
  private timer: number = -1
  private resource: string = ''
  private owner: string = ''
  private counter: number = 0

  owns(sessionId:string):boolean {
    return !!sessionId && this.owner === api.userId && this.resource.endsWith('/avatar-shares/'+sessionId+'/')
  }
  stop(): void {
    this.epoch++
    clearTimeout(this.timer)
    if (this.resource && this.owner === api.userId) api.delete(this.resource).catch(() => {})
    this.resource = ''
    this.counter = 0
  }
  private authorized(key: number): boolean {
    return key === this.epoch && this.owner === api.userId && !!api.token && !api.guest
  }
  async start(ctx: common.UIAbilityContext, place: Place, avatar: boolean, notify: (s: string) => void): Promise<void> {
    if (!place.boundary_revision || !place.room_id || !api.token || api.guest) {
      notify('当前地点无法共享位置')
      return
    }
    this.stop()
    const key = this.epoch
    const owner = api.userId
    this.owner = owner
    try {
      const boundary = await boundaryFor(place)
      if (!this.authorized(key)) return
      const access = await abilityAccessCtrl.createAtManager().requestPermissionsFromUser(ctx,
        ['ohos.permission.APPROXIMATELY_LOCATION', 'ohos.permission.LOCATION'])
      if (!this.authorized(key)) return
      if (access.authResults.length !== 2 || access.authResults.some((r: number) => r !== 0)) {
        notify('未获得精确定位权限')
        return
      }
      const input: Start = {
        boundary_revision: place.boundary_revision, client_session_id: uuid(), takeover: false, policy_version: 1
      }
      if (!avatar) input.room_id = place.room_id
      const path = IM + (avatar ? 'rooms/' + place.room_id + '/avatar-shares/' : 'presence/sessions/')
      const lease = JSON.parse(await api.post(path, JSON.stringify(input))) as Lease
      const resource = path + lease.session_id + '/'
      if (!this.authorized(key)) {
        if (owner === api.userId) api.delete(resource).catch(() => {})
        return
      }
      this.resource = resource
      this.sample(key, avatar, boundary, place.boundary_revision, lease, notify)
    } catch (_) {
      if (this.authorized(key)) { this.stop(); notify('无法开始共享，请检查地点边界、定位权限或当前会话') }
    }
  }
  private async sample(key: number, avatar: boolean, boundary: Boundary, revision: number,
    lease: Lease, notify: (s: string) => void): Promise<void> {
    if (!this.authorized(key)) return
    try {
      const fix = await geoLocationManager.getCurrentLocation()
      if (!this.authorized(key)) return
      const age = Date.now() - fix.timeStamp
      if (!(fix.accuracy > 0 && fix.accuracy <= 100 && age >= -10000 && age <= 30000)) {
        this.stop()
        notify('未获得有效定位，已停止共享')
        return
      }
      const point = new Point(fix.latitude, fix.longitude)
      if (!contains(boundary, point)) {
        this.stop()
        notify('不在地点边界内，已停止共享')
        return
      }
      const body: Fix = {
        generation: lease.generation, seq: String(++this.counter), boundary_revision: revision,
        sampled_at: new Date(fix.timeStamp).toISOString(), accuracy_band: fix.accuracy <= 50 ? 'good' : 'medium'
      }
      if (avatar) body.point = point
      else body.area_key = 'g:' + Math.floor(point.lon * 100) + ':' + Math.floor(point.lat * 100)
      await api.put(this.resource, JSON.stringify(body))
      if (!this.authorized(key)) return
      notify('')
      this.timer = setTimeout(() => this.sample(key, avatar, boundary, revision, lease, notify),
        1000 * Math.max(30, lease.interval_seconds))
    } catch (_) {
      if (this.authorized(key)) { this.stop(); notify('位置更新失败，已停止共享') }
    }
  }
}
