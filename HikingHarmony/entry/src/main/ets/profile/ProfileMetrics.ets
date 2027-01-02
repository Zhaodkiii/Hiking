// Match the 402-point reference on phones without stretching controls on tablets.
// Keep fp for user text scaling and a useful minimum target width on narrow devices.
export function profileScale(width:number):number {
  return width>0 ? Math.max(0.88,Math.min(1,width/402)) : 1
}
