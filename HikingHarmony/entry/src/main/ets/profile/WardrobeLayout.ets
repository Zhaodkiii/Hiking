// SwiftUI's geometry excludes the navigation and home indicator insets.
export class WardrobeLayout {
  panel:number
  compact:boolean
  top:number
  avatar:number
  viewer:number
  constructor(height:number) {
    const available = Math.max(240,height)
    this.top = available < 510 ? 16 : 57
    const inset = available < 510 ? 10 : 34
    const body = available-this.top-inset
    this.compact = body < 660
    this.avatar = this.compact ? 48 : 66
    this.panel = Math.min(body*0.57,Math.max(310,body*0.435))+inset
    this.viewer = available-this.panel
  }
}

export function rotateByDrag(start:number,offset:number):number {
  return (start+offset*180/(Math.PI*92))%360
}
