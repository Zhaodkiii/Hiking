import { webSocket } from '@kit.NetworkKit'
import { BusinessError } from '@kit.BasicServicesKit'
import { api } from '../core/Api'
import { IM, encode, uuid, socketURL } from './Common'

interface Ticket {
  socket_path: string
  ticket: string
}
interface OutgoingFrame {
  type:string
  id:string
  ticket?:string
  room_id?:string
  after?:string
  visibility_revision?:number
}
interface Frame {
  type: string
  heartbeat_seconds?: number
  watermark?: string
}

// A connection is scoped to one owner and one room. Never put a ticket in a URL,
// reuse one after a disconnect, or send credentials to a server-supplied host.
export class Live {
  private epoch: number = 0
  private channel?: webSocket.WebSocket
  private owner: string = ''
  private room: string = ''
  private revision: number = 0
  watermark: string = '0'
  private delay: number = 1000
  private retry: number = -1
  private beat: number = -1
  private timeout: number = -1
  private sync: number = -1
  private signal: (revoked: boolean) => void = () => {}

  open(room: string, revision: number, signal: (revoked: boolean) => void): void {
    this.close()
    this.room = room
    this.owner = api.userId
    this.revision = revision
    this.signal = signal
    this.delay = 1000
    this.connect(this.epoch)
  }

  close(): void {
    this.epoch++
    clearTimeout(this.retry)
    clearTimeout(this.timeout)
    clearTimeout(this.sync)
    this.sync = -1
    clearInterval(this.beat)
    if (this.channel) this.channel.close().catch(() => {})
    this.channel = undefined
  }

  private valid(epoch: number): boolean {
    return this.epoch === epoch && this.owner === api.userId && !!api.token
  }

  private reset(epoch: number): void {
    if (!this.valid(epoch)) return
    this.close()
    const next = this.epoch
    this.retry = setTimeout(() => this.connect(next), this.delay)
    this.delay = Math.min(30000, this.delay * 2)
  }

  private write(epoch: number, frame: OutgoingFrame): void {
    if (this.valid(epoch) && this.channel) {
      this.channel.send(encode(frame)).catch(() => this.reset(epoch))
    }
  }

  private async connect(epoch: number): Promise<void> {
    if (!this.valid(epoch)) return
    try {
      const ticket = JSON.parse(await api.post(IM + 'realtime-tickets/', '{}')) as Ticket
      if (!this.valid(epoch)) return
      const target=socketURL(api.baseUrl,ticket.socket_path)
      if (!ticket.ticket || !target) return
      const ws = webSocket.createWebSocket()
      this.channel = ws
      this.timeout = setTimeout(() => this.reset(epoch), 15000)
      ws.on('open', () => this.write(epoch, {type:'auth', id:uuid(), ticket:ticket.ticket}))
      ws.on('message', (err: BusinessError, payload: string | ArrayBuffer) => {
        if (!this.valid(epoch)) return
        if (err || typeof payload !== 'string' || payload.length > 65536) {
          this.reset(epoch)
          return
        }
        try {
          const frame = JSON.parse(payload) as Frame
          this.read(epoch, frame)
        } catch (_) {
          this.reset(epoch)
        }
      })
      ws.on('close', () => this.reset(epoch))
      ws.on('error', () => this.reset(epoch))
      await ws.connect(target)
    } catch (_) {
      this.reset(epoch)
    }
  }

  private read(epoch: number, frame: Frame): void {
    clearTimeout(this.timeout)
    this.timeout = setTimeout(() => this.reset(epoch), 55000)
    if (frame.type === 'access.revoked') {
      this.close()
      this.signal(true)
      return
    }
    if (frame.type === 'error') {
      this.reset(epoch)
      return
    }
    if (frame.type === 'ready') {
      this.delay = 1000
      if (this.room) this.write(epoch, {type:'subscribe', id:uuid(), room_id:this.room,
        after:this.watermark, visibility_revision:this.revision})
      clearInterval(this.beat)
      this.beat = setInterval(() => {
        if (!this.valid(epoch)) {
          if (this.epoch === epoch) this.close()
          return
        }
        const ping: OutgoingFrame = {type:'ping',id:uuid()}
        if (this.room) {
          ping.room_id = this.room
          ping.after = this.watermark
        }
        this.write(epoch, ping)
      }, 1000 * Math.max(5, Math.min(30, frame.heartbeat_seconds || 25)))
    }
    if (frame.type === 'pong' && (!this.room || frame.watermark === this.watermark)) return
    if (this.sync === -1) this.sync = setTimeout(() => {
      this.sync = -1
      if (this.valid(epoch)) this.signal(false)
    }, 200)
  }
}
