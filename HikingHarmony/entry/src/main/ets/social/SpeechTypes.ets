// PCM16 mono @16 kHz. Core Speech Kit accepts exactly 20 ms or 40 ms packets.
export const FRAME_BYTES = 640
export const MAX_FRAMES = 3000

export interface RecognitionEvents {
  started:()=>void
  completed:(text:string)=>void
  failed:()=>void
}
export interface Recognizer {
  listen:(events:RecognitionEvents)=>void
  write:(data:Uint8Array)=>void
  finish:()=>void
  close:()=>void
}

// Microphone callbacks need not fall on recognition frame boundaries.
export class SpeechFrames {
  private buffer:Uint8Array = new Uint8Array(FRAME_BYTES)
  private used:number = 0
  frames:number = 0
  private deliver:(data:Uint8Array)=>void
  constructor(write:(data:Uint8Array)=>void) { this.deliver=write }
  append(chunk:Uint8Array):void {
    let offset = 0
    while (offset < chunk.length && this.frames < MAX_FRAMES) {
      const count = Math.min(FRAME_BYTES-this.used,chunk.length-offset)
      this.buffer.set(chunk.subarray(offset,offset+count),this.used)
      this.used += count
      offset += count
      if (this.used === FRAME_BYTES) this.flush()
    }
  }
  flush():void {
    if (!this.used || this.frames>=MAX_FRAMES) return
    const packet = this.buffer
    this.used = 0
    this.buffer = new Uint8Array(FRAME_BYTES)
    this.frames++
    this.deliver(packet)
  }
}
