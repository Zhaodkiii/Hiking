import { UIAbility } from '@kit.AbilityKit'
import { window } from '@kit.ArkUI'

export default class EntryAbility extends UIAbility {
  onForeground(): void { AppStorage.setOrCreate('hiking.map.foreground',true) }
  onBackground(): void { AppStorage.setOrCreate('hiking.map.foreground',false) }

  async onWindowStageCreate(stage: window.WindowStage): Promise<void> {
    const main = stage.getMainWindowSync()
    await main.setWindowLayoutFullScreen(true)
    await main.setWindowSystemBarProperties({ statusBarColor: '#00000000', statusBarContentColor: '#152F28' })
    await stage.loadContent('pages/Index')
  }
}
