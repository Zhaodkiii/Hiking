import { fileIo as fs } from '@kit.CoreFileKit'
import { api, publicRegions } from '../core/Api'

// Only application-owned, re-downloadable content belongs here. In particular
// never enumerate the cache root itself, which can hold uploads in progress.
export const cacheLabels:string[] = ['公开页面','图片','线路浏览与解析','在线地图']
const folders:string[] = ['public-pages','public-images','route-resources','map-tiles']
const uuid = /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i

export function fileSize(bytes:number):string {
  if (bytes < 0) return '暂不可用'
  if (bytes === 0) return '0 kB'
  if (bytes < 1000) return bytes + ' 字节'
  if (bytes < 1000000) return Math.round(bytes/1000)+' kB'
  if (bytes < 1000000000) return (bytes/1000000).toFixed(1)+' MB'
  return (bytes/1000000000).toFixed(2)+' GB'
}

export function totalSize(sizes:number[],selected:boolean[]):number {
  let bytes = 0
  for (let i=0;i<sizes.length;i++) {
    if (selected[i] && sizes[i] > 0) bytes += sizes[i]
  }
  return bytes
}

async function readDirectory(dir:string):Promise<string[]> {
  if (!fs.accessSync(dir)) return []
  return (await fs.listFile(dir)).filter((name:string) => !name.includes('/') && name !== '.' && name !== '..')
}

export async function offlineBytes(filesDir:string):Promise<number> {
  const root = filesDir + '/hiking-routes-' + encodeURIComponent(api.baseUrl)
  let bytes = 0
  for (const group of await readDirectory(root)) {
    if (!uuid.test(group)) continue
    const dir = root + '/' + group
    if (!fs.accessSync(dir+'/manifest')) continue
    for (const item of await readDirectory(dir)) {
      const stat = await fs.stat(dir+'/'+item)
      if (stat.isFile()) bytes += stat.size
    }
  }
  return bytes
}

export async function inspectCategory(cacheDir:string,index:number,remove:boolean = false,
  stop:()=>boolean = () => false):Promise<number> {
  if (!folders[index]) throw new Error('未知的缓存分类')
  const root = cacheDir + '/' + folders[index]
  let bytes = 0
  if (index === 0 && !stop()) {
    bytes += publicRegions.bytes
    if (remove) publicRegions.clear()
  }
  for (const item of await readDirectory(root)) {
    if (stop()) break
    if (item.endsWith('.tmp') || item.endsWith('.part')) continue
    const path = root + '/' + item
    const stat = await fs.stat(path)
    if (!stat.isFile()) continue
    if (remove) await fs.unlink(path)
    bytes += stat.size
  }
  return bytes
}
