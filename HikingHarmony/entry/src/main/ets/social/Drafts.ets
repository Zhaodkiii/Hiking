import { preferences } from '@kit.ArkData'
import { common } from '@kit.AbilityKit'
import { api } from '../core/Api'

// Never share drafts between installations, API origins, or user accounts.
export class Drafts {
  private store?: preferences.Preferences
  private owner: string = ''
  start(context?: common.Context): void {
    this.owner = api.baseUrl + '|' + api.userId + '|'
    if (context && api.userId) {
      try {
        this.store = preferences.getPreferencesSync(context, {name:'room_drafts'})
      } catch (_) {}
    }
  }
  get(room: string): string {
    return this.store?.getSync(this.owner + room, '') as string || ''
  }
  save(room: string, value: string): void {
    if (!this.store || !room) return
    try {
      if (value) this.store.putSync(this.owner + room, value)
      else this.store.deleteSync(this.owner + room)
      this.store.flush().catch(() => {})
    } catch (_) {}
  }
}
