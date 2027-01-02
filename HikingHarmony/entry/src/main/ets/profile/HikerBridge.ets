import { HikerMesh, loadMesh, releaseMesh, renderFrame as renderNative } from 'libhiker.so'
export { HikerMesh, loadMesh, releaseMesh }
export function renderFrame(model:HikerMesh,pose:Float32Array,w:number,h:number):Promise<ArrayBuffer> {
  return renderNative(model,pose.buffer,w,h)
}
