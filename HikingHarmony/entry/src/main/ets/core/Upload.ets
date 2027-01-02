import { cryptoFramework } from '@kit.CryptoArchitectureKit'
import { http } from '@kit.NetworkKit'

export interface Upload {
  method: string
  url: string
  headers: Record<string,string>
  max_bytes: number
}
export async function digest(name: string, data: ArrayBuffer): Promise<Uint8Array> {
  const md = cryptoFramework.createMd(name)
  await md.update({data:new Uint8Array(data)})
  return (await md.digest()).data
}

export async function putSigned(up: Upload, payload: ArrayBuffer): Promise<void> {
  if (!up?.url.startsWith('https://') || up.method !== 'PUT' || !payload.byteLength || !(payload.byteLength <= up.max_bytes)) {
    throw new Error('上传授权失效，请重新选择')
  }
  const request = http.createHttp()
  try {
    const result = await request.request(up.url,{method:http.RequestMethod.PUT,header:up.headers,extraData:payload})
    if (result.responseCode < 200 || result.responseCode > 299) throw new Error('图片上传失败，请重试')
  } finally {
    request.destroy()
  }
}
