import { speechRecognizer } from '@kit.CoreSpeechKit'
import { util } from '@kit.ArkTS'
import { Recognizer, RecognitionEvents } from './SpeechTypes'

export function supportsSpeech():boolean {
  return canIUse('SystemCapability.AI.SpeechRecognizer')
}

// Huawei defines online=1 as OFFLINE. Never use a network engine for voice drafts.
export async function createRecognizer():Promise<Recognizer> {
  const engine = await speechRecognizer.createEngine({
    language:'zh-CN',online:1,extraParams:{'locate':'CN','recognizerMode':'long'}
  })
  const id = util.generateRandomUUID()
  let closed = false
  let text = ''
  return {
    listen:(events:RecognitionEvents) => {
      engine.setListener({
        onStart:(key:string,_message:string) => { if (!closed && key===id) events.started() },
        onEvent:(_key:string,_code:number,_message:string) => {},
        onResult:(key:string,result:speechRecognizer.SpeechRecognitionResult) => {
          if (closed || key!==id) return
          if (result.isFinal || result.isLast) text += result.result
          if (result.isLast) events.completed(text)
        },
        onComplete:(key:string,_message:string) => { if (!closed && key===id) events.completed(text) },
        onError:(key:string,_code:number,_message:string) => { if (!closed && key===id) events.failed() }
      })
      engine.startListening({sessionId:id,audioInfo:{audioType:'pcm',sampleRate:16000,soundChannel:1,sampleBit:16}})
    },
    write:(data:Uint8Array) => engine.writeAudio(id,data),
    finish:() => engine.finish(id),
    close:() => {
      if (closed) return
      closed = true
      try { if (engine.isBusy()) engine.cancel(id) } catch (_) {}
      try { engine.shutdown() } catch (_) {}
    }
  }
}
