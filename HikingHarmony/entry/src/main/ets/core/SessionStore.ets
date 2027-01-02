import { asset } from '@kit.AssetStoreKit'
import { util } from '@kit.ArkTS'
import { BusinessError } from '@kit.BasicServicesKit'
import { Installation } from './Protocol'

const LIMIT = 1024
const MAX_PARTS = 16
const prefix = 'session-v2:'

function decodeText(bytes:Uint8Array):string {
  return util.TextDecoder.create('utf-8').decodeToString(bytes)
}

// All parts remain in Asset Store. The original alias is the commit point.
// A crash during a write must leave the previous installation readable.
export class SessionStore {
  private encoder = new util.TextEncoder()
  private key:string
  private bank:number = -1
  private count:number = 0
  constructor(root:string) { this.key = 'OnTrail.session.' + root }

  private query(name:string):asset.AssetMap {
    const q:asset.AssetMap = new Map()
    q.set(asset.Tag.ALIAS,this.encoder.encodeInto(name))
    return q
  }
  private put(name:string,bytes:Uint8Array):void {
    const q = this.query(name)
    q.set(asset.Tag.SECRET,bytes)
    q.set(asset.Tag.CONFLICT_RESOLUTION,asset.ConflictResolution.OVERWRITE)
    asset.addSync(q)
  }
  private get(name:string):Uint8Array {
    const q = this.query(name)
    q.set(asset.Tag.RETURN_TYPE,asset.ReturnType.ALL)
    return asset.querySync(q)[0].get(asset.Tag.SECRET) as Uint8Array
  }
  private part(bank:number,index:number):string { return this.key + '.' + bank + '.' + index }
  private cleanup(bank:number,count:number):void {
    for (let i=0;i<count;i++) {
      try { asset.removeSync(this.query(this.part(bank,i))) } catch (_) { /* Reused by the next write. */ }
    }
  }
  read():Installation | undefined {
    let header:string
    try { header = decodeText(this.get(this.key)) }
    catch (err) {
      if ((err as BusinessError).code === asset.ErrorCode.NOT_FOUND) return undefined
      throw err as Error
    }
    if (!header.startsWith(prefix)) return JSON.parse(header) as Installation
    const fields = header.slice(prefix.length).split(':')
    const bank = Number(fields[0])
    const size = Number(fields[1])
    if ((bank !== 0 && bank !== 1) || !Number.isInteger(size) || size <= 0 || size > LIMIT*MAX_PARTS) {
      throw new Error('登录信息索引损坏')
    }
    const full = new Uint8Array(size)
    const count = Math.ceil(size/LIMIT)
    for (let i=0;i<count;i++) {
      const block = this.get(this.part(bank,i))
      if (block.length !== Math.min(LIMIT,size-i*LIMIT)) throw new Error('登录信息不完整')
      full.set(block,i*LIMIT)
    }
    const saved = JSON.parse(decodeText(full)) as Installation
    this.bank = bank
    this.count = count
    return saved
  }
  save(current:Installation):void {
    const bytes = this.encoder.encodeInto(JSON.stringify(current))
    if (bytes.length > LIMIT*MAX_PARTS) throw new Error('登录信息过长')
    const bank = this.bank === 0 ? 1 : 0
    const count = bytes.length <= LIMIT ? 0 : Math.ceil(bytes.length/LIMIT)
    try {
      for (let i=0;i<count;i++) this.put(this.part(bank,i),bytes.slice(i*LIMIT,(i+1)*LIMIT))
      this.put(this.key,count ? this.encoder.encodeInto(prefix+bank+':'+bytes.length) : bytes)
    } catch (err) {
      this.cleanup(bank,count)
      throw err as Error
    }
    this.cleanup(this.bank,this.count)
    this.count = count
    this.bank = count ? bank : -1
  }
}
