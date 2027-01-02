import { common } from '@kit.AbilityKit'
import { camera, cameraPicker } from '@kit.CameraKit'
import { fileIo as fs, fileUri } from '@kit.CoreFileKit'
import { photoAccessHelper } from '@kit.MediaLibraryKit'
import { image } from '@kit.ImageKit'
import { distance, validMark } from './Track'
import { Shot, session } from './Session'

export interface Condition {
  name: string
  symbol: string
  glyph: string
}

// Persist the original symbol identifiers, not the presentation glyphs.
export const conditions: Condition[] = [
  {name:'路标', symbol:'flag.fill', glyph:'🚩'}, {name:'积水', symbol:'water.waves', glyph:'💧'},
  {name:'危险', symbol:'exclamationmark.triangle', glyph:'⚠️'}, {name:'障碍物', symbol:'road.lanes', glyph:'🪵'},
  {name:'营地', symbol:'tent.fill', glyph:'⛺️'}, {name:'水源', symbol:'spigot.fill', glyph:'⛲️'},
  {name:'风景', symbol:'mountain.2.fill', glyph:'🌄'}, {name:'野生动物', symbol:'pawprint', glyph:'🦌'},
  {name:'泥泞', symbol:'drop', glyph:'🥾'}, {name:'积雪', symbol:'snowflake', glyph:'❄️'},
  {name:'结冰', symbol:'thermometer.snowflake', glyph:'🧊'}, {name:'植被茂密', symbol:'leaf', glyph:'🌿'},
  {name:'有毒植物', symbol:'allergens', glyph:'☠️'}, {name:'侵蚀', symbol:'mountain.2', glyph:'🪨'},
  {name:'野花', symbol:'camera.macro', glyph:'🌼'}, {name:'蚊虫', symbol:'ant', glyph:'🦟'},
  {name:'秋叶', symbol:'leaf.fill', glyph:'🍁'}
]

export function removeShots(shots: Shot[]): void {
  for (const shot of shots) {
    if (session.ownsPhoto(shot.path) && fs.accessSync(shot.path)) fs.unlinkSync(shot.path)
  }
}

function capturePosition(shot: Shot): void {
  const sample = session.last
  const location = session.markerFix
  if (!session.active || !sample || !location || !validMark(sample, shot.time) || !validMark(location, shot.time) ||
    sample.time > shot.time || distance(sample, location) > 20) return
  shot.segment = sample.segment
  let meters = 0
  for (let i = session.points.length - 1; i > 0; --i) {
    if (session.points[i - 1].segment !== sample.segment) break
    meters += distance(session.points[i - 1], session.points[i])
  }
  shot.offset = Math.round(meters * 1000)
}

export async function photograph(context: common.UIAbilityContext): Promise<Shot[]> {
  const shot = new Shot(session.newAlbumPath())
  capturePosition(shot)
  let saved = false
  try {
    fs.closeSync(fs.openSync(shot.path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC))
    const result = await cameraPicker.pick(context, [cameraPicker.PickerMediaType.PHOTO], {
      cameraPosition: camera.CameraPosition.CAMERA_POSITION_BACK, saveUri: fileUri.getUriFromPath(shot.path)
    })
    if (result.resultCode !== 0 || !fs.statSync(shot.path).size) return []
    saved = true
    return [shot]
  } finally {
    if (!saved && fs.accessSync(shot.path)) fs.unlinkSync(shot.path)
  }
}

// Re-encode library images inside the sandbox. Never retain a temporary picker URI.
export async function gallery(limit: number): Promise<Shot[]> {
  const selection = await new photoAccessHelper.PhotoViewPicker().select({
    MIMEType: photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE, maxSelectNumber: limit
  })
  const shots: Shot[] = []
  try {
    for (const uri of selection.photoUris.slice(0, limit)) {
      const shot = new Shot(session.newAlbumPath())
      shots.push(shot)
      await renderImage(uri, shot.path, 0, false)
    }
    return shots
  } catch {
    removeShots(shots)
    throw new Error('无法读取照片，请重新选择')
  }
}

export async function renderImage(uri: string, path: string, angle: number, square: boolean): Promise<void> {
  const f = fs.openSync(uri, fs.OpenMode.READ_ONLY)
  let source: image.ImageSource | undefined
  let bitmap: image.PixelMap | undefined
  const packer = image.createImagePacker()
  try {
    source = image.createImageSource(f.fd)
    const size = (await source.getImageInfo()).size
    const factor = Math.min(1, 4096 / Math.max(size.width, size.height))
    bitmap = await source.createPixelMap({
      editable: true, desiredSize: {
        width: Math.max(1, Math.round(size.width * factor)), height: Math.max(1, Math.round(size.height * factor))
      }
    })
    if (angle) await bitmap.rotate(angle)
    if (square) {
      const dimensions = (await bitmap.getImageInfo()).size
      const side = Math.min(dimensions.width, dimensions.height)
      await bitmap.crop({
        x: Math.floor((dimensions.width - side) / 2), y: Math.floor((dimensions.height - side) / 2),
        size: { width: side, height: side }
      })
    }
    const data = await packer.packing(bitmap, { format: 'image/jpeg', quality: 93 })
    const out = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC)
    try {
      if (fs.writeSync(out.fd, data) !== data.byteLength) throw new Error('未能保存照片')
      fs.fsyncSync(out.fd)
    } finally {
      fs.closeSync(out)
    }
  } finally {
    bitmap?.release()
    source?.release()
    packer.release()
    fs.closeSync(f)
  }
}
