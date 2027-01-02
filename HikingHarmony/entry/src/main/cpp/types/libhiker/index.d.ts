// A model holds an immutable copy of the bundled glTF binary, shared by the
// portrait and the full-body actor. Native async work keeps its own reference.
export interface HikerMesh { readonly geometry: unique symbol }
export const loadMesh: (bytes: Uint8Array) => HikerMesh
export const renderFrame: (mesh: HikerMesh, pose: ArrayBuffer, width: number, height: number) => Promise<ArrayBuffer>
export const releaseMesh: (mesh: HikerMesh) => void
