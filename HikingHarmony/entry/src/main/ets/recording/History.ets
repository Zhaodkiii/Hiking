import { fileUri } from '@kit.CoreFileKit'
import { api } from '../core/Api'
import { Frame, Point as Place, Pin, Stroke, fit } from '../explore/Models'
import { TrailMap } from '../explore/TrailMap'
import { Point } from './Track'
import { ReplayPath, Pose, Elevation } from './Replay'
import { Hike, Mark, Shot, session } from './Session'
import { Glyph, RoundControl, duration, lines } from './Shared'
import { ReviewEditor } from './Review'
import { Publish } from './Publish'
import { importGpx, exportGpx } from './Gpx'
import { backup, restore, retryPending } from './Cloud'

let backHandler: (() => void) | undefined = undefined

export function historyBack(): boolean {
  if (!backHandler) return false
  backHandler()
  return true
}

interface CloudPage {
  items: CloudActivity[]
  next_page_token?: string
  snapshot_cursor: number
}
interface CloudActivity {
  activity_id: string
  activity_type: string
  started_at: string
  distance_m: number
  status: string
}

function label(h: Hike): string {
  return h.title || h.route || new Date(h.start).toLocaleDateString() + ' · ' + h.activity
}

@Component
export struct History {
  initial: string = ''
  cloud: boolean = false
  navigate: (route: string, id: string) => void = () => {}
  close: () => void = () => {}
  pick: (name: string, path: Point[]) => void = () => {}
  @State private page: string = ''
  @State private tab: number = 0
  @State private search: string = ''
  @State private items: Hike[] = []
  @State private selected: Hike = new Hike()
  @State private frame: Frame = new Frame()
  @State private paths: Stroke[] = []
  @State private marks: Pin[] = []
  @State private progress: number = 1
  @State private playing: boolean = false
  @State private speed: number = 1
  @State private hint: string = ''
  @State private busy: boolean = false
  @State private remote: CloudActivity[] = []
  @State private syncSince: number = 0
  @State private wifiOnly: boolean = false
  @State private cursor: string = ''
  @State private canPlay: boolean = false
  @State private altitude: string = ''
  @State private grade: string = ''
  @State private showChart: boolean = false
  private replay: ReplayPath = new ReplayPath([])
  private chart: CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true))
  private scrubTime: number = 0
  private lastFrame: number = 0
  private renderPoints: Point[] = []
  private originalIndices: number[] = []
  private points: Point[] = []
  private timer: number = -1
  private owner: string = ''

  private returnPage = (): void => { this.back() }

  aboutToAppear(): void {
    backHandler = this.returnPage
    this.owner = api.userId
    this.syncSince = session.sync.since
    this.wifiOnly = session.sync.wifi
    this.items = session.history()
    if (this.syncSince && !this.cloud) {
      retryPending(getContext(this).cacheDir).then((count: number) => {
        if (count && this.owner === api.userId) {
          this.items = session.history()
          if (this.page === 'detail') this.selected = this.items.find((h: Hike) => h.id === this.selected.id) ?? this.selected
        }
      }).catch((e: Error) => { this.hint = '待同步 · ' + e.message })
    }
    if (this.initial === 'import') {
      this.initial = ''
      this.tab = 0
      this.chooseFile()
      return
    }
    const found = this.items.find((h: Hike) => h.id === this.initial)
    if (found) {
      this.open(found)
    } else if (this.cloud) {
      this.loadCloud()
    }
  }

  aboutToDisappear(): void {
    if (backHandler === this.returnPage) backHandler = undefined
    this.stop()
  }

  private async job(action: () => Promise<void>): Promise<void> {
    if (this.busy) {
      return
    }
    this.busy = true
    this.hint = ''
    try {
      await action()
    } catch (e) {
      this.hint = (e as Error).message || '操作失败，请重试'
    } finally {
      this.busy = false
    }
  }

  private setSync(since: number, wifi: boolean): void {
    try {
      session.saveSync(since, wifi)
      this.syncSince = since
      this.wifiOnly = wifi
    } catch {
      this.hint = '无法保存同步设置，请检查登录状态'
    }
  }

  private toggleSync(): void {
    const active = this.syncSince > 0
    AlertDialog.show({
      title: active ? '关闭自动同步？' : '开启同步并恢复？',
      message: active ? '不会删除现有云端或本地数据。' :
        '之后新开始的活动在结束时将自动私密上传轨迹、标记和原始照片。云端已有活动可以逐条恢复。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: active ? '关闭' : '开启', action: () => {
        this.setSync(active ? 0 : Date.now(), this.wifiOnly)
      } }
    })
  }

  private loadCloud(more: boolean = false): void {
    this.page = 'cloud'
    if (!api.token || api.guest) {
      return
    }
    this.job(async () => {
      const data = JSON.parse(await api.get('hiking/activities/?limit=50' + (more ? this.cursor : ''))) as CloudPage
      if (api.userId !== this.owner) {
        return
      }
      const done = data.items.filter((a: CloudActivity) => a.status === 'finished')
      this.remote = more ? this.remote.concat(done) : done
      this.cursor = data.next_page_token ? '&snapshot_cursor=' + data.snapshot_cursor + '&page_token=' +
        encodeURIComponent(data.next_page_token) : ''
    })
  }

  private open(h: Hike): void {
    try {
      this.points = session.read(h)
      this.selected = h
      this.progress = 1
      this.replay = new ReplayPath(this.points)
      this.canPlay = this.replay.length > 0
      this.showChart = this.replay.profile.length > 1
      this.altitude = ''
      this.grade = ''
      this.prepareDrawing()
      this.paths = lines(this.renderPoints)
      this.frame = fit(this.paths, undefined, 280, 180)
      this.marks = h.marks.map((m: Mark) => new Pin(m.id, m.title, new Place(m.point.lat, m.point.lon), '#C5512A'))
      this.page = 'detail'
      this.hint = ''
    } catch {
      this.hint = '无法读取轨迹，原文件已保留'
    }
  }

  private stop(): void {
    clearInterval(this.timer)
    this.playing = false
  }

  private prepareDrawing(): void {
    this.renderPoints = []
    this.originalIndices = []
    const stride = Math.max(1, Math.ceil(this.points.length / 1800))
    for (let i = 0; i < this.points.length; ++i) {
      const p = this.points[i]
      if (i % stride === 0 || i === this.points.length - 1 || this.points[i - 1].segment !== p.segment ||
        this.points[i + 1].segment !== p.segment) {
        this.renderPoints.push(p)
        this.originalIndices.push(i)
      }
    }
  }

  private drawProfile(): void {
    const c = this.chart
    c.clearRect(0, 0, c.width, c.height)
    c.strokeStyle = '#15754B'
    c.lineWidth = 2
    c.beginPath()
    const range = Math.max(1, this.replay.maximum - this.replay.minimum)
    this.replay.profile.forEach((p: Elevation) => {
      const x = p.fraction * c.width
      const y = c.height - 6 - (p.altitude - this.replay.minimum) * (c.height - 12) / range
      if (p.gap) c.moveTo(x, y)
      else c.lineTo(x, y)
    })
    c.stroke()
    c.fillStyle = '#287CFF'
    c.fillRect(Math.min(this.progress * c.width, c.width - 2), 0, 2, c.height)
  }

  private scrub(v: number, seek: boolean): void {
    if (!this.canPlay) return
    this.progress = Math.min(1, Math.max(0, v))
    if (seek) this.scrubTime = this.replay.seconds(this.progress)
    const pose: Pose = this.replay.pose(this.progress)
    const grade = this.replay.grade(this.progress)
    this.altitude = pose.altitude === undefined ? '' : '海拔 ' + pose.altitude.toFixed(0) + ' m'
    this.grade = grade === undefined ? '' : '坡度 ' + grade.toFixed(1) + '%'
    let count = 0
    while (count < this.originalIndices.length && this.originalIndices[count] <= pose.index) ++count
    const path = lines(this.renderPoints, '#167BFE', count)
    const point = new Place(pose.lat, pose.lon)
    if (path.length > 0) path[path.length - 1].points.push(point)
    this.paths = path
    const pins = this.selected.marks.filter((m: Mark) => m.offset <= this.replay.length * this.progress)
      .map((m: Mark) => new Pin(m.id, m.title, new Place(m.point.lat, m.point.lon), '#C5512A'))
    pins.push(new Pin('here', this.replay.summit === this.progress ? '最高点' : '', point, '#167BFE'))
    this.marks = pins
    if (this.showChart) this.drawProfile()
    if (this.progress >= 1) this.stop()
  }

  private toggle(): void {
    if (this.playing) {
      this.stop()
      return
    }
    if (this.progress === 1) this.scrub(0, true)
    this.playing = true
    this.lastFrame = Date.now()
    this.timer = setInterval(() => {
      const now = Date.now()
      this.scrubTime += Math.max(0, Math.min(250, now - this.lastFrame)) / 1000 * this.speed
      this.lastFrame = now
      this.scrub(this.replay.progress(this.scrubTime), false)
    }, 50)
  }

  private filtered(): Hike[] {
    return this.items.filter((h: Hike) => (h.imported === (this.tab === 0)) &&
      label(h).toLowerCase().includes(this.search.trim().toLowerCase()))
  }

  private back(): void {
    if (this.busy) return
    if (this.page === 'publish' || this.page === 'review') {
      this.page = 'detail'
      return
    }
    this.stop()
    this.hint = ''
    if (this.page === 'detail' && this.cloud) {
      this.page = 'cloud'
    } else if (this.page === 'cloud' && !this.cloud || this.page === 'detail' && !this.initial) {
      this.page = ''
    } else {
      this.close()
    }
  }

  private backupSelected(): void {
    if (!api.token || api.guest) {
      this.navigate('login', '')
      return
    }
    const activity = this.selected
    AlertDialog.show({
      title: '同步到当前账号？',
      message: '轨迹、沿途标记和原始照片将私密上传。照片可能含有定位信息。请确认网络环境。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '上传', action: () => {
        this.job(async () => {
          await backup(activity, this.points, getContext(this).cacheDir)
          this.items = session.history()
          this.selected = this.items.find((h: Hike) => h.id === activity.id) ?? activity
          this.hint = '活动已备份'
        })
      } }
    })
  }

  private recover(id: string): void {
    this.job(async () => {
      const h = await restore(id, getContext(this).cacheDir)
      this.tab = 1
      this.items = session.history()
      this.open(h)
      this.hint = '已恢复到路线与活动'
    })
  }

  private chooseFile(): void {
    this.job(async () => {
      const h = await importGpx()
      if (h) {
        this.items = session.history()
        this.tab = 0
        this.open(h)
      }
    })
  }

  private remove(): void {
    AlertDialog.show({
      title: '删除本机记录？', message: '本机的轨迹、标记和照片将被删除，云端备份不受影响。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '删除', fontColor: '#D13831', action: () => {
        try {
          this.stop()
          session.remove(this.selected)
          this.items = session.history()
          this.back()
        } catch {
          this.hint = '删除失败，请检查本机记录'
        }
      } }
    })
  }

  @Builder
  private header() {
    Row() {
      RoundControl({ action: () => this.back() })
      Text(this.page === 'cloud' ? '徒步云同步' : this.page === 'detail' ? label(this.selected) : '我的')
        .fontWeight(FontWeight.Bold).fontSize(17).textAlign(TextAlign.Center).layoutWeight(1)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      if (this.page === '') {
        RoundControl({ type: 'add', label: '导入路线', action: () => this.chooseFile() })
      } else {
        Blank().width(44)
      }
    }.width('100%').height(56).margin({bottom: 5})
    if (this.busy) {
      LoadingProgress().height(24).width(24)
    }
    if (this.hint) {
      Text(this.hint).padding(8).fontSize(13).fontColor('#97552E')
    }
  }

  @Builder
  private listing() {
    Row() {
      ForEach(['路线', '活动'], (name: string, index: number) => {
        Text(name).textAlign(TextAlign.Center).fontSize(13).fontWeight(index === this.tab ? FontWeight.Bold : FontWeight.Normal)
          .height(28).layoutWeight(1).borderRadius(16).backgroundColor(index === this.tab ? '#FFFFFF' : Color.Transparent)
          .onClick(() => { this.tab = index })
      })
    }.backgroundColor('#EEEEF0').padding(2).height(32).borderRadius(18).width('100%')
    if (!this.filtered().length) {
      Column({ space: 10 }) {
        Glyph({ type: 'map', color: '#8A8B90', side: 53 })
        Text(this.search ? '未找到相关记录' : this.tab === 0 ? '暂无线路' : '暂无活动').fontSize(21).fontWeight(FontWeight.Bold)
        Text(this.tab === 0 ? '轻点右上角 + 导入路线，或从活动中生成。' : '结束并保存的活动将显示在这里。')
          .fontSize(14).fontColor('#8B8B90')
      }.padding({ top: 80 }).layoutWeight(1)
    } else {
      List({ space: 8 }) {
        ForEach(this.filtered(), (h: Hike) => {
          ListItem() {
            Row({ space: 14 }) {
              Glyph({ type: h.imported ? 'map' : 'walk', side: 28 })
              Column({ space: 5 }) {
                Text(label(h)).fontWeight(FontWeight.Bold)
                Text((h.totals.meters / 1000).toFixed(2) + ' km  ·  ' + duration(h.active) + '  ·  ↑' +
                  Math.round(h.totals.ascent) + ' m').fontColor('#838883').fontSize(13)
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              Glyph({ type: 'more', side: 16 })
            }.width('100%').padding(18).backgroundColor('#F5F7F5').borderRadius(21).onClick(() => this.open(h))
          }
        }, (h: Hike) => h.id)
      }.layoutWeight(1).margin({ top: 14 })
    }
    if (this.tab === 1) {
      Button('徒步云同步').width('100%').backgroundColor('#EDF4EE').fontColor('#164B32')
        .margin({ bottom: 12 }).onClick(() => this.loadCloud())
    }
    Row({ space: 7 }) {
      Glyph({ type: 'search', side: 20 })
      TextInput({ text: this.search, placeholder: this.tab === 0 ? '搜索路线' : '搜索活动' }).layoutWeight(1)
        .backgroundColor(Color.Transparent).padding(0).onChange((s: string) => { this.search = s })
    }.padding({ left: 14, right: 14 }).height(49).borderRadius(27).backgroundColor('#FAFAFA')
      .border({ width: 0.5, color: '#D7D7DB' }).width('95%')
  }

  @Builder
  private action(text: string, callback: () => void, tint: string = '#174D39') {
    Button(text).height(46).width('100%').fontSize(15).fontColor(tint).backgroundColor('#F0F5F2')
      .enabled(!this.busy).onClick(callback)
  }

  @Builder
  private details() {
    Scroll() {
      Column({ space: 13 }) {
        if (this.selected.count > 0) {
          Stack() {
            TrailMap({ frame: this.frame, strokes: this.paths, pins: this.marks })
          }.height(260).width('100%').borderRadius(24).clip(true)
        }
        if (this.canPlay) {
          if (this.showChart) {
            Canvas(this.chart).height(72).width('100%').backgroundColor('#F3F8F5').borderRadius(12)
              .onReady(() => this.drawProfile())
          }
          Row({ space: 10 }) {
            RoundControl({ type: this.playing ? 'pause' : 'resume', label: '轨迹回放', action: () => this.toggle() })
            Slider({ value: this.progress, min: 0, max: 1, step: 0.001 }).layoutWeight(1)
              .selectedColor('#16452A').onChange((v: number) => this.scrub(v, true))
            Button(this.speed + '×').fontColor('#15412D').backgroundColor('#EDF4EF')
              .onClick(() => { this.speed = this.speed === 4 ? 0.5 : this.speed * 2 })
          }.width('100%')
          if (this.altitude || this.grade) {
            Text(this.altitude + '   ' + this.grade).fontSize(13).fontColor('#16452A')
          }
        }
        Text((this.selected.totals.meters / 1000).toFixed(2) + ' km').fontSize(32).fontWeight(FontWeight.Bold)
        Text('耗时 ' + duration(this.selected.active) + '   爬升 ' + this.selected.totals.ascent.toFixed(0) +
          ' m   下降 ' + this.selected.totals.descent.toFixed(0) + ' m').fontSize(14)
        ForEach(this.selected.marks, (m: Mark) => {
          Column({ space: 6 }) {
            Text(m.title).fontWeight(FontWeight.Bold)
            Text(m.note).fontSize(14)
            ForEach(m.shots, (s: Shot) => {
              Image(fileUri.getUriFromPath(s.path)).height(180).width('100%').objectFit(ImageFit.Contain)
            }, (s: Shot) => s.path)
          }.width('100%').padding(15).backgroundColor('#FAFAFA').borderRadius(18)
        }, (m: Mark) => m.id)
        ForEach(this.selected.album ?? [], (path: string) => {
          Image(fileUri.getUriFromPath(path)).height(180).width('100%').objectFit(ImageFit.Contain)
        })
        if (!this.selected.imported) {
          if (this.selected.review) {
            Text('★'.repeat(this.selected.review.rating)).fontSize(25).fontColor('#F4AF00')
            Text(this.selected.review.notes ?? '').fontSize(15)
          }
          this.action(this.selected.review ? '编辑评价' : '添加评价', () => {
            this.stop()
            this.page = 'review'
          })
          if (this.selected.cloudRevision > 0 && !this.selected.reviewPending) {
            Text('已同步至云端 · 版本 ' + this.selected.cloudRevision).fontSize(13).fontColor('#174D39')
          } else {
            this.action('同步到云端', () => this.backupSelected())
          }
        }
        if (this.selected.count > 1) {
          this.action('设为参考线路', () => {
            if (this.initial || (!this.cloud && !session.hike)) {
              this.pick(label(this.selected), this.points)
            } else {
              this.hint = '请先结束当前活动'
            }
          })
          if (!this.selected.imported) {
            this.action('生成路线', () => {
              try {
                const h = new Hike()
                h.title = label(this.selected)
                h.end = Date.now()
                h.totals = this.selected.totals
                h.imported = true
                session.importRecord(h, this.points)
                this.items = session.history()
                this.tab = 0
                this.page = ''
                this.stop()
              } catch {
                this.hint = '生成路线失败'
              }
            })
          }
          this.action('导出 GPX', () => {
            this.job(async () => {
              if (await exportGpx(this.selected, this.points)) {
                this.hint = '已导出 GPX'
              }
            })
          })
        }
        if (!this.selected.imported && this.canPlay) {
          this.action(this.selected.cloudRevision > 0 ? '管理公开线路' : '隐私裁剪', () => {
            this.stop()
            this.page = 'publish'
          })
        }
        this.action('删除本机记录', () => this.remove(), '#BD342C')
      }.padding({ bottom: 14 }).width('100%')
    }.layoutWeight(1).scrollBar(BarState.Off)
  }

  @Builder
  private cloudList() {
    Text('账号同步').fontColor('#8F9193').width('90%').fontSize(15).margin({ top: 7, bottom: 9 })
    Row({ space: 12 }) {
      Glyph({ type: 'cloud', side: 25, color: '#00634D' })
      Text(!api.token || api.guest ? '登录后可以开启同步及恢复。' :
        this.syncSince > 0 ? '已开启同步 · 关闭自动同步' : '开启同步并恢复')
        .fontColor(!api.token || api.guest ? '#151615' : '#00634D').fontSize(16).layoutWeight(1)
    }.padding({left: 16, right: 16}).height(48).width('100%').backgroundColor('#FFFFFF').borderRadius(26).onClick(() => {
      if (!api.token || api.guest) this.navigate('login', '')
      else this.toggleSync()
    })
    if (api.token && !api.guest) {
      Text('照片上传').fontColor('#8F9193').width('90%').fontSize(15).margin({ top: 26, bottom: 9 })
      Row() {
        Text('仅使用 Wi-Fi 上传照片').fontSize(16).layoutWeight(1)
        Toggle({type: ToggleType.Switch, isOn: this.wifiOnly}).width(57).height(32).selectedColor('#00634D')
          .onChange((v: boolean) => this.setSync(this.syncSince, v))
      }.padding({left: 16, right: 14}).width('100%').height(48).backgroundColor('#FFFFFF').borderRadius(24)
    }
    Text('同步范围').fontColor('#8F9193').width('90%').fontSize(14).margin({ top: 26, bottom: 9 })
    Column({ space: 11 }) {
      Text('开启后，新活动结束时自动私密上传轨迹、沿途标记和照片。之前仅保存在本机的活动可在详情中单独同步。登录同一账号后，可逐条恢复已备份的活动。')
        .fontSize(15).lineHeight(22)
      Divider().color('#E8ECEA')
      Text('断网时可记录，待同步活动会留在本机。网络恢复后重新进入徒步记录可继续同步。')
        .fontSize(15).lineHeight(22)
    }.padding(16).width('100%').backgroundColor('#FFFFFF').borderRadius(24)
    if (api.token && !api.guest && (this.remote.length > 0 || this.syncSince > 0 || !!this.hint)) {
      Text('云端活动').fontColor('#8F9193').width('90%').fontSize(14).margin({ top: 18, bottom: 8 })
      List({ space: 10 }) {
        ForEach(this.remote, (a: CloudActivity) => {
          ListItem() {
            Row() {
              Text(a.started_at.slice(0, 10) + ' · ' + a.activity_type).layoutWeight(1)
              Text((a.distance_m / 1000).toFixed(2) + ' km').fontSize(12).margin({ right: 10 })
              Button('恢复').fontColor('#FFFFFF').fontSize(13).backgroundColor('#174D39').enabled(!this.busy)
                .onClick(() => this.recover(a.activity_id))
            }.padding(16).width('100%').backgroundColor('#FFFFFF').borderRadius(20)
          }
        }, (a: CloudActivity) => a.activity_id)
      }.layoutWeight(1)
      if (this.cursor) {
        this.action('加载更多', () => this.loadCloud(true))
      } else {
        this.action('刷新云端活动', () => this.loadCloud())
      }
    }
  }

  build() {
    if (this.page === 'review') {
      ReviewEditor({hike: this.selected, close: (saved: boolean) => {
        if (saved) {
          this.items = session.history()
          this.selected = this.items.find((h: Hike) => h.id === this.selected.id) ?? this.selected
          if (this.syncSince && this.selected.start >= this.syncSince) {
            this.job(async () => {
              await backup(this.selected, this.points, getContext(this).cacheDir, this.syncSince)
              this.items = session.history()
              this.selected = this.items.find((h: Hike) => h.id === this.selected.id) ?? this.selected
            })
          }
        }
        this.page = 'detail'
      }})
    } else if (this.page === 'publish') {
      Publish({ hike: this.selected, length: this.replay.length, close: () => { this.back() } })
    } else {
      Column() {
        this.header()
        if (this.page === 'detail') {
          this.details()
        } else if (this.page === 'cloud') {
          this.cloudList()
        } else {
          this.listing()
        }
      }.width('100%').height('100%').padding({ top: 52, bottom: 28, left: 16, right: 16 })
        .backgroundColor(this.page === 'cloud' ? '#F0F5F2' : '#FFFFFF')
    }
  }
}
