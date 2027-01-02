export const BUNDLE = 'cn.zhaodk.DreamHua'

interface Failure {
  message?: string
  code?: string
}
interface Envelope {
  code?: number
  msg?: string
  error?: Failure
  data?: Object
}
export class ApiError extends Error {
  status: number
  code: string
  constructor(status: number, code: string, message: string) {
    super(message)
    this.status = status
    this.code = code
  }
}

export function decode(status: number, text: string): string {
  let response: Envelope = {}
  if (text.trim()) {
    try {
      response = JSON.parse(text) as Envelope
    } catch (_) {
      throw new ApiError(status, 'invalid_json', '服务返回格式异常 (' + status + ')')
    }
  }
  if (!response || status < 200 || status >= 300 || Number(response.code ?? 0) !== 0) {
    const err: Failure = response?.error ?? (response?.data as Failure) ?? {}
    throw new ApiError(status, String(err.code ?? ''), err.message || response?.msg || '服务暂时不可用 (' + status + ')')
  }
  if (response.data === null) return '{}'
  const value: Object = response.data === undefined ? response : response.data
  if (Array.isArray(value)) {
    return JSON.stringify({ items: value })
  }
  return JSON.stringify(value)
}

export class SessionData {
  signedInAt: number = 0
  display_name: string = ''
  user_id: string | number = ''
  access_token: string = ''
  refresh_token: string = ''
  is_device_account: boolean = false
  method: string = ''
}
export class Installation {
  device_id: string = ''
  device_secret: string = ''
  session: SessionData = new SessionData()
}

export class Credentials {
  bundle_id: string = BUNDLE
  device_id: string
  device_secret?: string
  email?: string
  phone_number?: string
  scene?: string
  otp_id?: string
  code?: string
  refresh_token?: string
  constructor(install: Installation) {
    this.device_id = install.device_id
  }
}

export function otpBody(install: Installation, kind: string, target: string, otp: string = '', code: string = ''): string {
  const body = new Credentials(install)
  if (kind === 'phone') {
    body.phone_number = target.trim()
  } else {
    body.email = target.trim()
  }
  if (otp.length > 0) {
    body.otp_id = otp
    body.code = code
    if (install.session.is_device_account) {
      body.device_secret = install.device_secret
    }
  } else {
    body.scene = 'login'
  }
  return JSON.stringify(body)
}
