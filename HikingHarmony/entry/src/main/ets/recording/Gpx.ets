import { fileIo as fs, picker } from '@kit.CoreFileKit'
import { util } from '@kit.ArkTS'
import { Point, distance } from './Track'
import { Hike, session } from './Session'

// Accept GPX track or route point records only. Never resolve DTDs, entities or external resources.
function attribute(tag: string, name: string): number {
  const found = new RegExp('\\s' + name + '\\s*=\\s*["\']([+-]?\\d+(?:\\.\\d+)?)["\']', 'i').exec(tag)
  return found ? Number(found[1]) : NaN
}

export function parseGpx(text: string): Point[] {
  if (/<!DOCTYPE|<!ENTITY/i.test(text) || !/<(?:[\w.-]+:)?gpx[\s>]/i.test(text)) {
    throw new Error('请选择有效的 GPX 文件')
  }
  const raw = text.replace(/<!--[\s\S]*?-->/g, '').replace(/<!\[CDATA\[[\s\S]*?\]\]>/g, '')
  const tags = /<(?:[\w.-]+:)?(trkseg|rte|trkpt|rtept)\b[^>]*>/ig
  let hit = tags.exec(raw)
  let segment = 0
  const result: Point[] = []
  while (hit) {
    if (hit[1] === 'trkseg' || hit[1] === 'rte') {
      if (result.length) {
        segment++
      }
    } else {
      const lat = attribute(hit[0], 'lat')
      const lon = attribute(hit[0], 'lon')
      if (!(Math.abs(lat) <= 90 && Math.abs(lon) <= 180) || segment >= 4096 || result.length >= 500000) {
        throw new Error('坐标无效或轨迹过长')
      }
      const p = new Point(lat, lon, 0)
      p.segment = segment
      p.reason = 'imported'
      if (!hit[0].endsWith('/>')) {
        const end = raw.indexOf('</' + hit[1] + '>', tags.lastIndex)
        if (end >= 0) {
          const body = raw.slice(tags.lastIndex, end)
          const height = /<ele>\s*([+-]?[\d.]+)\s*<\/ele>/.exec(body)
          const time = /<time>\s*([^<]+)\s*<\/time>/.exec(body)
          if (height && Number.isFinite(Number(height[1]))) {
            p.height = Number(height[1])
          }
          if (time && Date.parse(time[1]) > 0) {
            p.time = Date.parse(time[1])
          }
          tags.lastIndex = end
        }
      }
      result.push(p)
    }
    hit = tags.exec(raw)
  }
  if (result.length < 2) {
    throw new Error('文件中的轨迹点不足')
  }
  return result
}

export async function importGpx(): Promise<Hike | undefined> {
  const uris = await new picker.DocumentViewPicker().select({ maxSelectNumber: 1, fileSuffixFilters: ['.gpx'] })
  if (!uris.length) {
    return undefined
  }
  const file = fs.openSync(uris[0], fs.OpenMode.READ_ONLY)
  let points: Point[]
  try {
    const size = fs.statSync(file.fd).size
    if (size < 1 || size > 32 * 1024 * 1024) {
      throw new Error('请选择 32 MB 以内的 GPX 文件')
    }
    const bytes = new ArrayBuffer(size)
    if (fs.readSync(file.fd, bytes) !== size) {
      throw new Error('文件读取不完整')
    }
    points = parseGpx(util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(bytes)))
  } finally {
    fs.closeSync(file)
  }
  const h = new Hike()
  h.end = Date.now()
  h.imported = true
  h.title = decodeURIComponent(uris[0].split('/').pop() ?? '导入路线').replace(/\.gpx$/i, '')
  for (let i = 1; i < points.length; ++i) {
    if (points[i].segment === points[i - 1].segment) {
      h.totals.meters += distance(points[i - 1], points[i])
    }
  }
  session.importRecord(h, points)
  return h
}

export async function exportGpx(h: Hike, points: Point[]): Promise<boolean> {
  const uris = await new picker.DocumentViewPicker().save({ newFileNames: ['OnTrail-' + h.id + '.gpx'] })
  if (!uris.length) {
    return false
  }
  const file = fs.openSync(uris[0], fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC)
  try {
    let data = '<?xml version="1.0" encoding="UTF-8"?><gpx version="1.1" creator="OnTrail" xmlns="http://www.topografix.com/GPX/1/1"><trk>'
    let current = -1
    for (const p of points) {
      if (p.segment !== current) {
        data += current < 0 ? '<trkseg>' : '</trkseg><trkseg>'
        current = p.segment
      }
      data += '<trkpt lat="' + p.lat + '" lon="' + p.lon + '">'
      if (p.height !== undefined) {
        data += '<ele>' + p.height + '</ele>'
      }
      if (p.time) {
        data += '<time>' + new Date(p.time).toISOString() + '</time>'
      }
      data += '</trkpt>'
      if (data.length > 65536) {
        if (fs.writeSync(file.fd, data) !== data.length) {
          throw new Error('写入失败，请检查存储空间')
        }
        data = ''
      }
    }
    data += '</trkseg></trk></gpx>'
    if (fs.writeSync(file.fd, data) !== data.length) {
      throw new Error('写入失败，请检查存储空间')
    }
    fs.fsyncSync(file.fd)
  } finally {
    fs.closeSync(file)
  }
  return true
}
