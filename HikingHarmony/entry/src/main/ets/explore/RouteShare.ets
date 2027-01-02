import { common } from '@kit.AbilityKit'
import { systemShare } from '@kit.ShareKit'
import { uniformTypeDescriptor } from '@kit.ArkData'

export async function showRouteShare(ctx:common.UIAbilityContext,title:string,content:string):Promise<void> {
  const data=new systemShare.SharedData({utd:uniformTypeDescriptor.UniformDataType.PLAIN_TEXT,title:title,content:content})
  const controller=new systemShare.ShareController(data)
  await controller.show(ctx,{})
}
