export class Crop {
  x: number
  y: number
  side: number
  output: number
  constructor(width:number,height:number,zoom:number,dx:number,dy:number,preview:number) {
    const min = Math.min(width,height)
    this.output = Math.min(1024,min)
    this.side = Math.max(1, Math.round(min / Math.min(4,Math.max(1,zoom))))
    this.x = Math.max(0,Math.min(width-this.side, Math.round((width-this.side)/2-dx*this.side/preview)))
    this.y = Math.max(0,Math.min(height-this.side, Math.round((height-this.side)/2-dy*this.side/preview)))
  }
}
