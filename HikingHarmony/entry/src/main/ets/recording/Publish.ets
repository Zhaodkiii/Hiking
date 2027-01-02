import { util } from '@kit.ArkTS'
import { http } from '@kit.NetworkKit'
import { api } from '../core/Api'
import { fit, Frame, Stroke, Point as Place } from '../explore/Models'
import { TrailMap } from '../explore/TrailMap'
import { digest, sha } from './Cloud'
import { Hike, session } from './Session'
import { PublicationPath } from './PublicationPath'
import { Point } from './Track'
import { RoundControl } from './Shared'

interface PublicRoute {
  id: string
  version_id: string
  status: string
  title: string
}
interface Owned { items: PublicRoute[] }
interface Geometry {
  type: string
  coordinates: number[][][]
}
interface Details {
  title: string
  difficulty: string
  version_id: string
  version_no: number
  description: string
  route_type: string
  coverage: string
  distance_m: number
  waypoints: string[]
  photos: string[]
  elevation_profile: number[][][]
  id?: string
  geometry?: Geometry
  route_id?: string
  activity_id?: string
  source_revision?: number
  segments?: number[][][]
  trim_start_m?: number
  trim_end_m?: number
  files?: string[]
}
interface EmptyMarkers {
  route_id: string
  version_no: number
  waypoints: string[]
  photos: string[]
}
interface Meta {
  file_id: string
  path: string
  sha256: string
  size: number
  role?: string
  required?: boolean
  content_md5?: string
}
interface Asset {
  data: ArrayBuffer
  manifest: Meta
  upload: Meta
}
interface Manifest {
  schema_version: number
  route_id: string
  version_id: string
  version_no: number
  route: Details
  bbox: number[]
  total_bytes: number
  files: Meta[]
}
interface Batch {
  route_id: string
  version_id: string
  files: Meta[]
}
interface Access {
  file_id: string
  token: string
  headers: Record<string, string>
  url: string
}
interface Grants { items: Access[] }
interface Visibility {
  activity_id: string
  expected_version_id: string
  visibility: string
}

async function asset(path: string, role: string, content: string): Promise<Asset> {
  const data = new util.TextEncoder().encodeInto(content).buffer as ArrayBuffer
  const sum = await sha(data)
  const md5 = new util.Base64Helper().encodeToStringSync(await digest('MD5', data))
  const id = util.generateRandomUUID()
  const result: Asset = {
    data: data,
    manifest: { file_id: id, path: path, sha256: sum, size: data.byteLength, role: role, required: true },
    upload: { file_id: id, path: path, sha256: sum, size: data.byteLength, content_md5: md5 }
  }
  return result
}

function checkOwner(h: Hike): void {
  if (!api.token || api.guest || api.userId !== h.owner || !h.cloudRevision) throw new Error('请先登录并同步活动')
}

async function publish(h: Hike, path: PublicationPath, title: string, difficulty: string, left: number, right: number): Promise<void> {
  checkOwner(h)
  const rid = util.generateRandomUUID()
  const version = util.generateRandomUUID()
  const summary: Details = {
    id: rid, title: title, difficulty: difficulty, version_id: version, version_no: 1, description: '',
    route_type: 'point_to_point', coverage: left + right > 0 ? 'partial' : 'complete',
    distance_m: Math.round(path.meters), waypoints: [], photos: [], elevation_profile: [],
    geometry: { type: 'MultiLineString', coordinates: path.geometry(2048) }
  }
  const geometry: Geometry = { type: 'MultiLineString', coordinates: path.geometry(12000) }
  const markers: EmptyMarkers = { route_id: rid, version_no: 1, waypoints: [], photos: [] }
  const track = await asset('track.geojson', 'track', JSON.stringify(geometry))
  const points = await asset('waypoints.json', 'waypoints', JSON.stringify(markers))
  const manifest: Manifest = {
    schema_version: 1, route_id: rid, version_id: version, version_no: 1, route: summary, bbox: path.bounds,
    total_bytes: track.data.byteLength + points.data.byteLength, files: [track.manifest, points.manifest]
  }
  const assets: Asset[] = [track, points, await asset('offline/manifest.json', 'manifest', JSON.stringify(manifest))]
  const batch: Batch = { route_id: rid, version_id: version, files: assets.map((a: Asset) => a.upload) }
  checkOwner(h)
  const grants = JSON.parse(await api.post('hiking/route-file-uploads/', JSON.stringify(batch))) as Grants
  const tokens: string[] = []
  for (const a of assets) {
    checkOwner(h)
    const grant = grants.items.find((g: Access) => g.file_id === a.upload.file_id)
    if (!grant || !grant.token || !/^https:\/\/[^/@?#]+\//i.test(grant.url)) throw new Error('上传授权无效')
    const request = http.createHttp()
    try {
      const reply = await request.request(grant.url, {
        method: http.RequestMethod.PUT, extraData: a.data, header: grant.headers
      })
      if (reply.responseCode < 200 || reply.responseCode >= 300) throw new Error('公开线路文件上传失败')
      tokens.push(grant.token)
    } finally {
      request.destroy()
    }
  }
  checkOwner(h)
  const request: Details = {
    route_id: rid, title: title, difficulty: difficulty, version_id: version, version_no: 1, description: '',
    route_type: summary.route_type, coverage: summary.coverage, distance_m: summary.distance_m,
    waypoints: [], photos: [], elevation_profile: [], activity_id: h.id, source_revision: h.cloudRevision,
    segments: path.geometry(2048), trim_start_m: left, trim_end_m: right, files: tokens
  }
  await api.post('hiking/route-publications/', JSON.stringify(request), version)
}

@Component
export struct Publish {
  hike: Hike = new Hike()
  length: number = 0
  close: () => void = () => {}
  @State private current: PublicRoute | undefined = undefined
  @State private title: string = ''
  @State private left: number = 0
  @State private right: number = 0
  @State private difficulty: number = 1
  @State private strokes: Stroke[] = []
  @State private frame: Frame = new Frame()
  @State private busy: boolean = false
  @State private ready: boolean = false
  @State private hint: string = ''
  private points: Point[] = []
  private path?: PublicationPath

  aboutToAppear(): void {
    this.points = session.read(this.hike)
    const initial = Math.min(200, Math.floor(this.length / 5))
    this.left = this.hike.trimStart ?? initial
    this.right = this.hike.trimEnd ?? initial
    this.update()
    this.refresh()
  }

  private async refresh(): Promise<void> {
    this.ready = false
    if (!this.hike.cloudRevision) return
    try {
      checkOwner(this.hike)
      const owned = JSON.parse(await api.get('hiking/me/routes/?activity_id=' + this.hike.id)) as Owned
      this.current = owned.items[0]
      this.ready = true
    } catch {
      this.hint = '未能确认公开状态'
    }
  }

  private update(): void {
    const path = new PublicationPath(this.points, this.length, this.left, this.right)
    this.path = path
    try {
      this.strokes = path.geometry(2048).map((line: number[][]) =>
        new Stroke(line.map((p: number[]) => new Place(p[1], p[0]))))
      this.frame = fit(this.strokes)
      this.hint = ''
    } catch {
      this.strokes = []
      this.hint = '公开轨迹过短或分段过多'
    }
  }

  private storeTrim(): void {
    this.hike.trimStart = this.left
    this.hike.trimEnd = this.right
    session.save(this.hike)
  }

  private actionName(): string {
    return this.current ? (this.current.status === 'published' ? '设为私有' : '恢复公开') : '发布为公开线路'
  }

  private async submit(): Promise<void> {
    if (this.busy || !this.ready || !this.path) return
    this.busy = true
    try {
      checkOwner(this.hike)
      if (this.current) {
        const request: Visibility = {
          activity_id: this.hike.id, expected_version_id: this.current.version_id,
          visibility: this.current.status === 'published' ? 'private' : 'public'
        }
        await api.post('hiking/routes/' + this.current.id + '/visibility/', JSON.stringify(request))
      } else {
        this.storeTrim()
        await publish(this.hike, this.path, this.title.trim(), ['easy','moderate','hard','expert'][this.difficulty],
          this.left, this.right)
      }
      this.hint = '已更新公开状态'
    } catch (e) {
      this.hint = (e as Error).message || '操作未确认，请刷新公开状态'
    } finally {
      await this.refresh()
      this.busy = false
    }
  }

  private confirm(): void {
    AlertDialog.show({
      title: this.actionName(),
      message: this.current ? (this.current.status === 'published' ? '确认后停止新增公开浏览和下载，已下载副本无法收回。' :
        '恢复上次发布的版本，不会公开后来添加的私人内容。') :
        '其他人可以查看和下载裁剪后的轨迹。照片、时间、标记不公开。请仔细检查起点、终点和途中经过的位置。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '确认', action: () => this.submit() }
    })
  }

  @Builder
  private trim(start: boolean) {
    Text((start ? '起点隐藏 ' : '终点隐藏 ') + (start ? this.left : this.right) + ' 米').fontSize(15)
    Slider({ value: start ? this.left : this.right, min: 0, max: Math.max(1,
      Math.min(1000000, Math.floor(this.length) - (start ? this.right : this.left) - 1)), step: 1 })
      .selectedColor('#146040').enabled(!this.busy)
      .onChange((v: number) => {
        if (start) this.left = Math.round(v)
        else this.right = Math.round(v)
        this.update()
      })
  }

  build() {
    Column() {
      Row() {
        RoundControl({ action: () => { if (!this.busy) this.close() } })
        Text('管理公开线路').fontSize(17).fontWeight(FontWeight.Bold).layoutWeight(1).textAlign(TextAlign.Center)
        Blank().width(44)
      }.width('100%').height(60)
      Scroll() {
        Column({space: 14}) {
          if (this.current) {
            Text(this.current.title).fontSize(22).fontWeight(FontWeight.Bold)
            Text(this.current.status === 'published' ? '公开' : '私有')
          } else {
            Stack() {
              TrailMap({ frame: this.frame, strokes: this.strokes })
            }.height(210).width('100%').borderRadius(22).clip(true)
            Text('仅预览裁剪后公开的轨迹，原始活动不变。').fontSize(13).fontColor('#66756A')
            this.trim(true)
            this.trim(false)
            if (this.hike.cloudRevision) {
              TextInput({ text: this.title, placeholder: '线路名称' }).maxLength(120).onChange((v: string) => { this.title = v })
              Row({ space: 6 }) {
                ForEach(['简单','适中','困难','专业'], (label: string, i: number) => {
                  Button(label).fontSize(14).layoutWeight(1).fontColor(this.difficulty === i ? '#FFFFFF' : '#164325')
                    .backgroundColor(this.difficulty === i ? '#164325' : '#F1F6F2').onClick(() => { this.difficulty = i })
                })
              }.width('100%')
            }
            Button('保存隐私裁剪').width('100%').fontColor('#174D39').backgroundColor('#EDF5F0')
              .enabled(!this.busy && !!this.strokes.length).onClick(() => {
                try {
                  this.storeTrim()
                  this.hint = '已保存裁剪范围'
                } catch {
                  this.hint = '保存失败'
                }
              })
          }
          if (this.hike.cloudRevision) {
            Button(this.ready ? this.actionName() : '刷新公开状态').width('100%').backgroundColor('#174D39')
              .enabled(!this.busy && (!this.ready || !!this.current || (!!this.strokes.length && !!this.title.trim())))
              .onClick(() => {
                if (!this.ready) this.refresh()
                else this.confirm()
              })
          } else {
            Text('完成私密同步后可以发布公开线路。').fontSize(13)
          }
          Text(this.hint).fontSize(13).fontColor('#985126')
        }.width('100%').padding(4)
      }.layoutWeight(1)
    }.width('100%').height('100%').backgroundColor('#FFFFFF').padding({ top: 45, left: 16, right: 16, bottom: 24 })
  }
}
