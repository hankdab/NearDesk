import { UIAbility } from '@kit.AbilityKit'
import { window } from '@kit.ArkUI'
import { foreground } from './platform/Client'

export default class EntryAbility extends UIAbility {
  async onWindowStageCreate(stage: window.WindowStage): Promise<void> {
    try {
      const win = await stage.getMainWindow()
      await win.setPreferredOrientation(window.Orientation.AUTO_ROTATION_RESTRICTED)
    } catch (_) {
      // A locked orientation is fine. Layout always uses the actual viewport.
    }
    try { await stage.loadContent('pages/Index') } catch (_) { foreground.stop() }
  }
  onBackground(): void { foreground.stop() }
  onWindowStageDestroy(): void { foreground.stop() }
  onDestroy(): void { foreground.stop() }
}
