import { abilityAccessCtrl, common, wantAgent } from '@kit.AbilityKit'
import { backgroundTaskManager } from '@kit.BackgroundTasksKit'
import { geoLocationManager } from '@kit.LocationKit'
import { fileIo as fs } from '@kit.CoreFileKit'
import { util } from '@kit.ArkTS'
import { api } from '../core/Api'
import { Guidance, Point, Totals, TrackEngine, validMark } from './Track'

export class Shot {
  path: string
  time: number = Date.now()
  segment?: number
  offset?: number
  constructor(path: string) {
    this.path = path
  }
}

export class Mark {
  id: string = util.generateRandomUUID()
  title: string = '标记位置'
  note: string = ''
  category: string = 'other'
  shots: Shot[] = []
  time: number = Date.now()
  point: Point
  offset: number

  constructor(point: Point, offset: number) {
    this.point = point
    this.offset = offset
  }
}

export class ReviewData {
  rating: number = 0
  reasons: string[] = []
  notes: string = ''
  difficulty?: string
  conditions: string[] = []
  access: string[] = []
  parking_cost?: string
  parking_size?: string
  photo_attachment_ids: string[] = []
  cover_attachment_id?: string
}

export class Hike {
  review?: ReviewData
  draftReview?: ReviewData
  reviewPending: boolean = false
  id: string = util.generateRandomUUID()
  owner: string = api.userId
  activity: string = '徒步'
  title: string = ''
  start: number = Date.now()
  checkpoint: number = this.start
  end: number = 0
  active: number = 0
  totals: Totals = new Totals()
  marks: Mark[] = []
  album: string[] = []
  count: number = 0
  route: string = ''
  routeReversed: boolean = false
  alternateRoute: boolean = false
  imported: boolean = false
  cloudRevision: number = 0
  trimStart?: number
  trimEnd?: number
}

export function locationPoint(loc: geoLocationManager.Location): Point {
  const p = new Point(loc.latitude, loc.longitude, loc.timeStamp, loc.accuracy)
  p.height = loc.altitude
  p.vertical = loc.altitudeAccuracy
  p.speed = loc.speed >= 0 ? loc.speed : undefined
  p.speedAccuracy = loc.speedAccuracy
  return p
}

function write(path: string, data: string, append: boolean): void {
  const f = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY |
    (append ? fs.OpenMode.APPEND : fs.OpenMode.TRUNC))
  try {
    const bytes = new util.TextEncoder().encodeInto(data)
    let offset = 0
    while (offset < bytes.byteLength) {
      const n = fs.writeSync(f.fd, bytes.buffer.slice(offset))
      if (!n) {
        throw new Error('无法保存轨迹，请检查存储空间')
      }
      offset += n
    }
    fs.fsyncSync(f.fd)
  } finally {
    fs.closeSync(f)
  }
}

export async function requestLocation(context: common.UIAbilityContext): Promise<void> {
  const grants = await abilityAccessCtrl.createAtManager().requestPermissionsFromUser(context,
    ['ohos.permission.APPROXIMATELY_LOCATION', 'ohos.permission.LOCATION'])
  if (grants.authResults.length !== 2 || grants.authResults.some((code: number) => code !== 0)) {
    throw new Error('请在系统设置中允许精确定位')
  }
  if (!geoLocationManager.isLocationEnabled()) {
    throw new Error('请打开系统定位服务')
  }
}

// One journal per activity. Only the small header is rewritten. fsync data before publishing its count.
export class SyncPreference {
  since: number = 0
  wifi: boolean = false
}

export class Session {
  sync: SyncPreference = new SyncPreference()
  hike?: Hike
  points: Point[] = []
  reference: Point[] = []
  routeName: string = ''
  reversed: boolean = false
  guidance: Guidance = new Guidance()
  last?: Point
  markerFix?: Point
  warning: string = ''
  active: boolean = false
  private directory: string = ''
  private context?: common.UIAbilityContext
  private owner: string = ''
  private engine?: TrackEngine
  private runningSince: number = 0
  private before: number = 0
  private timer: number = -1
  private background: boolean = false
  private pending: boolean = false
  private failure: boolean = false

  attach(context: common.UIAbilityContext): void {
    this.context = context
    if (this.directory && this.owner === api.userId && !this.failure) {
      return
    }
    if (this.active) {
      this.pause()
    }
    this.reset()
    this.owner = api.userId
    this.directory = context.filesDir + '/hikes-' + encodeURIComponent(api.baseUrl + '|' + (this.owner || '_guest'))
    if (!fs.accessSync(this.directory)) {
      fs.mkdirSync(this.directory)
    }
    this.sync = new SyncPreference()
    const prefs = this.directory + '/sync'
    if (fs.accessSync(prefs)) {
      try {
        this.sync = JSON.parse(fs.readTextSync(prefs)) as SyncPreference
      } catch {
        this.warning = '未能读取同步偏好，自动同步已关闭'
      }
    }
    const drafts = this.history(true)
    if (drafts.length > 0) {
      const h = drafts[0]
      this.points = this.read(h, true)
      this.hike = h
      this.routeName = h.route
      this.reversed = h.routeReversed ?? false
      const ref = this.directory + '/' + h.id + (h.alternateRoute ? '.route.alt' : '.route')
      if (h.route && fs.accessSync(ref)) {
        this.reference = JSON.parse(fs.readTextSync(ref)) as Point[]
      }
      this.warning = '已恢复未完成的记录，继续将开启新轨迹段'
    }
  }

  saveSync(since: number, wifi: boolean): void {
    if (this.owner !== api.userId || api.guest || !api.token) throw new Error('请先登录')
    const next = new SyncPreference()
    next.since = since
    next.wifi = wifi
    const path = this.directory + '/sync'
    write(path + '.tmp', JSON.stringify(next), false)
    fs.renameSync(path + '.tmp', path)
    this.sync = next
  }

  history(drafts: boolean = false): Hike[] {
    const items: Hike[] = []
    for (const file of fs.listFileSync(this.directory)) {
      if (!/^[0-9a-f-]{36}\.json$/i.test(file)) {
        continue
      }
      try {
        const h = JSON.parse(fs.readTextSync(this.directory + '/' + file)) as Hike
        if (h.owner === this.owner && h.id + '.json' === file && (h.end === 0) === drafts) {
          items.push(h)
        }
      } catch {
        this.warning = '有活动文件无法读取，原文件已保留'
      }
    }
    return items.sort((a: Hike, b: Hike) => b.start - a.start)
  }

  read(h: Hike, repair: boolean = false): Point[] {
    const path = this.directory + '/' + h.id + '.points'
    if (!fs.accessSync(path) && h.count === 0) {
      return []
    }
    const raw = fs.readTextSync(path)
    const lines = raw.split('\n')
    const points: Point[] = []
    for (let i = 0; i < h.count; ++i) {
      points.push(JSON.parse(lines[i]) as Point)
    }
    if (repair && (lines.length !== h.count + 1 || lines[h.count] !== '')) {
      write(path + '.tmp', h.count ? lines.slice(0, h.count).join('\n') + '\n' : '', false)
      fs.renameSync(path + '.tmp', path)
    }
    return points
  }

  save(h: Hike): void {
    if (h.owner !== this.owner || !/^[0-9a-f-]{36}$/i.test(h.id)) {
      throw new Error('记录所属账号不匹配')
    }
    const path = this.directory + '/' + h.id + '.json'
    write(path + '.tmp', JSON.stringify(h), false)
    fs.renameSync(path + '.tmp', path)
  }

  importRecord(h: Hike, samples: Point[]): void {
    if (this.owner !== api.userId || h.owner !== this.owner || !/^[0-9a-f-]{36}$/i.test(h.id) || !h.end) {
      throw new Error('无法导入此活动')
    }
    const path = this.directory + '/' + h.id
    if (fs.accessSync(path + '.json')) {
      throw new Error('本机已有这条活动，未覆盖')
    }
    h.count = samples.length
    if (samples.length > 0) {
      write(path + '.points', samples.map((p: Point) => JSON.stringify(p)).join('\n') + '\n', false)
    }
    this.save(h)
  }

  remove(h: Hike): void {
    if (this.owner !== api.userId || h.owner !== this.owner || this.active && h === this.hike) {
      throw new Error('无法删除此记录')
    }
    const prefix = this.directory + '/' + h.id
    fs.unlinkSync(prefix + '.json')
    for (const path of [prefix + '.points', prefix + '.route', prefix + '.route.alt']) {
      if (fs.accessSync(path)) {
        fs.unlinkSync(path)
      }
    }
    const photos = h.album.slice()
    h.marks.forEach((m: Mark) => m.shots.forEach((s: Shot) => photos.push(s.path)))
    for (const path of photos) {
      if (this.ownsPhoto(path) && fs.accessSync(path)) {
        fs.unlinkSync(path)
      }
    }
    if (this.hike === h) {
      this.reset()
    }
  }

  newAlbumPath(): string {
    return this.directory + '/' + util.generateRandomUUID() + '.jpg'
  }

  ownsPhoto(path: string): boolean {
    return path.startsWith(this.directory + '/') && /^[0-9a-f-]{36}\.jpg$/i.test(path.slice(this.directory.length + 1))
  }

  private reset(): void {
    this.warning = ''
    this.failure = false
    this.hike = undefined
    this.last = undefined
    this.markerFix = undefined
    this.reference = []
    this.routeName = ''
    this.reversed = false
    this.guidance = new Guidance()
    this.points = []
  }

  elapsed(): number {
    return this.active ? this.before + Math.max(0, Date.now() - this.runningSince) : this.hike?.active ?? 0
  }

  // Commit the new path to the inactive file first. A failed header write
  // must leave the previous route usable, even after an unexpected shutdown.
  replaceReference(name:string, path:Point[], reversed:boolean):void {
    if (this.owner !== api.userId || this.pending || this.failure) throw new Error('记录状态已更新，请重新进入')
    if (path.length && (!name || !path.every((p:Point) => Math.abs(p.lat)<=90 && Math.abs(p.lon)<=180) ||
      !path.some((p:Point,i:number) => i>0 && path[i-1].segment === p.segment &&
        (path[i-1].lat !== p.lat || path[i-1].lon !== p.lon)))) throw new Error('参考线路缺少有效轨迹')
    const h = this.hike
    if (h) {
      const previous = h.route
      const priorSlot = h.alternateRoute ?? false
      const priorDirection = h.routeReversed ?? false
      const prefix = this.directory + '/' + h.id
      if (path.length) write(prefix + (priorSlot ? '.route' : '.route.alt'),JSON.stringify(path),false)
      h.route = name
      h.alternateRoute = !priorSlot
      h.routeReversed = reversed
      try {
        this.save(h)
      } catch (_) {
        h.route = previous
        h.alternateRoute = priorSlot
        h.routeReversed = priorDirection
        throw new Error('无法保存参考线路，已保留原线路')
      }
      const old = prefix + (priorSlot ? '.route.alt' : '.route')
      try { if (fs.accessSync(old)) fs.unlinkSync(old) } catch (_) { /* Removed with this hike. */ }
    }
    this.reference = path
    this.routeName = name
    this.reversed = reversed
    this.guidance = new Guidance()
    if (this.active && this.markerFix) this.guidance.update(this.markerFix,path,Date.now())
  }

  private checkpoint(): void {
    const h = this.hike
    if (h) {
      h.active = this.elapsed()
      h.checkpoint = Date.now()
      this.save(h)
    }
  }

  private onFix = (loc: geoLocationManager.Location): void => {
    const h = this.hike
    if (!this.active || !this.engine || !h) {
      return
    }
    if (this.owner !== api.userId) {
      this.pause()
      return
    }
    const p = locationPoint(loc)
    const now = Date.now()
    if (validMark(p, now) && p.time > (this.markerFix?.time ?? 0)) {
      this.markerFix = p
    }
    this.guidance.update(p, this.reference, now)
    const batch = this.engine.ingest(p, now)
    if (batch.length === 0) {
      return
    }
    try {
      write(this.directory + '/' + h.id + '.points',
        batch.map((fix: Point) => JSON.stringify(fix)).join('\n') + '\n', true)
      this.points.push(...batch)
      this.last = this.points[this.points.length - 1]
      h.count = this.points.length
      this.checkpoint()
    } catch {
      this.failWrite()
    }
  }

  private failWrite(): void {
    this.stop()
    this.failure = true
    this.warning = '保存失败，已停止定位。请检查空间并重新进入，恢复到最后一次成功保存的记录。'
  }

  async start(activity: string, title: string): Promise<void> {
    const context = this.context
    if (!context || this.pending || this.active || this.failure) {
      return
    }
    this.pending = true
    this.warning = ''
    try {
      await requestLocation(context)
      if (this.owner !== api.userId) {
        throw new Error('账号已切换，请重新进入')
      }
      const h = this.hike ?? new Hike()
      if (!this.hike) {
        h.activity = activity
        h.route = title
        h.routeReversed = this.reversed
        if (this.reference.length) {
          write(this.directory + '/' + h.id + '.route', JSON.stringify(this.reference), false)
        }
        this.save(h)
        this.hike = h
      }
      this.before = h.active
      this.runningSince = Date.now()
      this.last = undefined
      this.markerFix = undefined
      this.engine = new TrackEngine(this.runningSince, h.totals, h.count ? this.points[h.count - 1].segment + 1 : 0)
      const request: geoLocationManager.LocationRequest = {
        priority: geoLocationManager.LocationRequestPriority.ACCURACY,
        timeInterval: 1, distanceInterval: 0, maxAccuracy: 100
      }
      geoLocationManager.on('locationChange', request, this.onFix)
      this.active = true
      this.timer = setInterval(() => {
        if (this.owner !== api.userId) {
          this.pause()
        } else if (Date.now() - h.checkpoint >= 10000) {
          try {
            this.checkpoint()
          } catch {
            this.failWrite()
          }
        }
      }, 1000)
      try {
        const agent = await wantAgent.getWantAgent({
          wants: [{ bundleName: context.abilityInfo.bundleName, abilityName: context.abilityInfo.name }],
          actionType: wantAgent.OperationType.START_ABILITY,
          requestCode: 61, actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
        })
        if (!this.active) {
          return
        }
        await backgroundTaskManager.startBackgroundRunning(context, backgroundTaskManager.BackgroundMode.LOCATION, agent)
        this.background = true
        if (!this.active) {
          this.stop()
        } else if (abilityAccessCtrl.createAtManager().checkAccessTokenSync(
          context.applicationInfo.accessTokenId, 'ohos.permission.LOCATION_IN_BACKGROUND') !== 0) {
          this.warning = '锁屏前请在设置中将位置信息设为「始终允许」'
        }
      } catch {
        this.warning = '后台定位未启用，请保持前台录制'
      }
    } finally {
      this.pending = false
    }
  }

  private stop(): void {
    this.active = false
    clearInterval(this.timer)
    this.engine = undefined
    try {
      geoLocationManager.off('locationChange', this.onFix)
    } catch {
      this.warning = '定位订阅已失效'
    }
    if (this.context && this.background) {
      this.background = false
      backgroundTaskManager.stopBackgroundRunning(this.context).catch(() => {
        this.warning = '未能关闭后台任务，请检查系统通知'
      })
    }
  }

  pause(): void {
    if (this.active) {
      try {
        this.checkpoint()
        this.stop()
      } catch {
        this.failWrite()
      }
    }
  }

  finish(atCheckpoint: boolean): Hike {
    const h = this.hike
    if (this.active || !h || this.failure || h.owner !== api.userId) {
      throw new Error('请先暂停录制并确认当前账号')
    }
    h.end = atCheckpoint ? h.checkpoint : Date.now()
    try {
      this.save(h)
    } catch {
      h.end = 0
      throw new Error('活动保存失败，请先保留草稿')
    }
    this.reset()
    return h
  }
}

export const session = new Session()
