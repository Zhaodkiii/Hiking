import { http } from '@kit.NetworkKit'
import { SessionStore } from './SessionStore'
import { util } from '@kit.ArkTS'
import { BusinessError } from '@kit.BasicServicesKit'
import { ApiError, BUNDLE, Credentials, decode, Installation, otpBody, SessionData } from './Protocol'

// The local QA server is reachable only through hdc reverse forwarding.
const ROOT = 'http://127.0.0.1:18291/api/v1/'
const encoder = new util.TextEncoder()
const sessionStore = new SessionStore(ROOT)

// A single in-memory entry for the public region selector. Do not generalise to
// search results, signed resources, authenticated requests or location queries.
class PublicRegions {
  private body:string = ''
  private expires:number = 0
  private generation:number = 0
  hits:number = 0
  misses:number = 0
  transferred:number = 0
  writes:number = 0
  rejected:number = 0
  bytes:number = 0
  get version():number { return this.generation }
  matches(method:string, path:string, bearer:string):boolean {
    return !bearer && method === 'GET' && path === 'hiking/regions/?limit=100'
  }
  read():string {
    if (this.body && Date.now() < this.expires) { this.hits++; return this.body }
    this.misses++
    return ''
  }
  clear():void {
    this.generation++
    this.body = ''
    this.bytes = 0
    this.expires = 0
  }
  store(version:number,value:string,headers:Record<string,string>):void {
    this.transferred++
    if (version !== this.generation) return
    const keys = Object.keys(headers)
    const control = keys.find((name:string) => name.toLowerCase() === 'cache-control')
    const policy = control ? String(headers[control]).toLowerCase() : ''
    const age = /(?:^|,)\s*max-age=(\d+)(?:\s*,|$)/.exec(policy)
    if (!age || !Number(age[1]) || /no-store|no-cache/.test(policy) ||
      keys.some((name:string) => name.toLowerCase() === 'set-cookie') ||
      value.length > 65536 || /https?:|signature|access_token|avatar_url|user_id/i.test(value)) {
      this.rejected++
      this.clear()
      return
    }
    this.body = value
    this.expires = Date.now() + Math.min(300,Number(age[1])) * 1000
    this.bytes = encoder.encodeInto(value).length
    this.writes++
  }
}
export const publicRegions = new PublicRegions()

class HikingApi {
  readonly baseUrl: string = ROOT
  private install: Installation = new Installation()
  private refreshing?: Promise<void>
  private epoch: number = 0
  private ready: boolean = false
  get token(): string { return this.install.session.access_token }
  get userId(): string { return String(this.install.session.user_id) }
  get guest(): boolean { return this.install.session.is_device_account }
  get signedInAt():number { return this.install.session.signedInAt || 0 }
  get displayName():string { return this.install.session.display_name || '' }
  get method(): string { return this.install.session.method }
  get deviceId(): string { return this.install.device_id }

  async init(): Promise<void> {
    if (this.ready) return
    const existing = sessionStore.read()
    if (existing) this.install = existing
    else {
      this.install.device_id = util.generateRandomUUID()
      const bytes = new Uint8Array(32)
      bytes.set(util.generateRandomBinaryUUID(), 0)
      bytes.set(util.generateRandomBinaryUUID(), 16)
      this.install.device_secret = new util.Base64Helper().encodeToStringSync(bytes)
      this.save(new SessionData())
    }
    this.ready = true
  }

  private save(session: SessionData): void {
    const next = new Installation()
    next.device_id = this.deviceId
    next.device_secret = this.install.device_secret
    next.session = session
    sessionStore.save(next)
    this.install = next
  }

  async sendCode(kind: string, target: string): Promise<string> {
    await this.init()
    return this.post('otp/' + kind + '/request/', otpBody(this.install, kind, target))
  }

  async login(kind: string, target: string = '', otp: string = '', code: string = ''): Promise<void> {
    await this.init()
    const nonce = ++this.epoch
    const device = new Credentials(this.install)
    device.device_secret = this.install.device_secret
    const path = kind === 'device' ? 'auth/device/login/' : 'otp/' + kind + '/verify/'
    const body = kind === 'device' ? JSON.stringify(device) : otpBody(this.install, kind, target, otp, code)
    const session = JSON.parse(await this.wire(http.RequestMethod.POST, path, body, '', '')) as SessionData
    if (!session.user_id || !session.access_token || !session.refresh_token || nonce !== this.epoch) {
      throw new Error('登录信息不完整或已变更')
    }
    session.signedInAt = Date.now()
    session.method = kind === 'phone' ? '手机号验证码' : kind === 'email' ? '邮箱验证码' : '游客'
    this.save(session)
    try {
      await this.post('device/register/', JSON.stringify({
        bundle_id: BUNDLE, device_id: this.deviceId, platform: 'harmonyos', app_version: '1.6.3',
        language_code: 'zh', region_code: 'CN', time_zone: 'Asia/Shanghai'
      }))
    } catch (_) {
      // A registration failure does not invalidate a verified account.
    }
  }

  async logout(): Promise<void> {
    const bearer = this.token
    this.epoch++
    this.save(new SessionData())
    if (bearer) await this.wire(http.RequestMethod.POST, 'auth/logout/', '{}', util.generateRandomUUID(), bearer)
  }

  get(path: string): Promise<string> { return this.request(http.RequestMethod.GET, path, '') }
  post(path: string, body: string = '{}', key?: string): Promise<string> {
    return this.request(http.RequestMethod.POST, path, body, key)
  }
  put(path: string, body: string = '{}', key?: string): Promise<string> {
    return this.request(http.RequestMethod.PUT, path, body, key)
  }
  patch(path: string, body: string, key?: string, ifMatch?: string): Promise<string> {
    return this.request('PATCH', path, body, key, ifMatch)
  }
  delete(path: string, body: string = '', key?: string, ifMatch?: string): Promise<string> {
    return this.request(http.RequestMethod.DELETE, path, body, key, ifMatch)
  }

  private async renew(nonce: number): Promise<void> {
    const request = new Credentials(this.install)
    request.refresh_token = this.install.session.refresh_token
    try {
      const pair = JSON.parse(await this.wire(http.RequestMethod.POST, 'auth/token/refresh/', JSON.stringify(request), '', '')) as SessionData
      if (this.epoch !== nonce || !pair.access_token || (pair.user_id && String(pair.user_id) !== this.userId)) {
        throw new Error('当前账号已更改')
      }
      const next = JSON.parse(JSON.stringify(this.install.session)) as SessionData
      next.access_token = pair.access_token
      next.refresh_token = pair.refresh_token || next.refresh_token
      this.save(next)
    } catch (e) {
      if (nonce === this.epoch && (e as ApiError).status === 401) {
        this.epoch++
        this.save(new SessionData())
      }
      throw e as Error
    }
  }

  private async request(method: http.RequestMethod | 'PATCH', path: string, body: string, key?: string, ifMatch?: string): Promise<string> {
    const nonce = this.epoch
    const bearer = this.token
    const operation = method === http.RequestMethod.GET ? '' : key || util.generateRandomUUID()
    let result = ''
    try {
      result = await this.wire(method, path, body, operation, bearer, ifMatch)
    } catch (e) {
      if (!bearer || nonce !== this.epoch || (e as ApiError).status !== 401) throw e as Error
      if (bearer === this.token) {
        if (!this.refreshing) this.refreshing = this.renew(nonce).finally(() => { this.refreshing = undefined })
        await this.refreshing
      }
      if (nonce !== this.epoch) throw new Error('当前账号已更改')
      result = await this.wire(method, path, body, operation, this.token, ifMatch)
    }
    if (this.epoch !== nonce) throw new Error('当前账号已更改')
    return result
  }

  private async wire(method: http.RequestMethod | 'PATCH', path: string, body: string, operation: string, bearer: string, ifMatch?: string): Promise<string> {
    const relative = path.replace(/^\/?(api\/v1\/)?/, '')
    if (relative.includes('://') || relative.startsWith('/') || relative.includes('..')) throw new Error('无效请求路径')
    const endpoint = relative.startsWith('admin/') ? ROOT.replace('v1/', 'admin/v1/') + relative.slice(6) : ROOT + relative
    const header: Record<string,string> = {
      'Accept': 'application/json', 'Content-Type': 'application/json', 'Accept-Language': 'zh-CN',
      'X-Request-ID': util.generateRandomUUID()
    }
    if (method === 'PATCH') header['X-Hiking-Method'] = 'PATCH'
    if (ifMatch) header['If-Match'] = ifMatch
    if (operation) header['Idempotency-Key'] = operation
    if (bearer) header['Authorization'] = 'Bearer ' + bearer
    const cacheable = publicRegions.matches(method,relative,bearer)
    const generation = publicRegions.version
    if (cacheable) {
      const saved = publicRegions.read()
      if (saved) return saved
    }
    const client = http.createHttp()
    try {
      const options: http.HttpRequestOptions = {
        method: method === 'PATCH' ? http.RequestMethod.POST : method, header: header, connectTimeout: 8000, readTimeout: 24000,
        expectDataType: http.HttpDataType.STRING, usingCache: false
      }
      if (body.length > 0) options.extraData = body
      const res = await client.request(endpoint, options)
      const decoded = decode(res.responseCode, res.result as string)
      if (cacheable && !this.token && res.responseCode === 200) {
        publicRegions.store(generation,decoded,res.header as Record<string,string>)
      }
      return decoded
    } finally {
      client.destroy()
    }
  }
}
export const api = new HikingApi()
