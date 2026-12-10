import util from '@ohos.util';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

/**
 * One install id shared by the Bonjour TXT record and the `hello` message.
 * PROTOCOL.md 2.1 requires hello.id to equal the TXT id, and the sender's
 * auto-connect memory is keyed on the service name derived from it. A fresh
 * UUID on every cold start therefore breaks zero-click reconnection — so the
 * id is persisted in app preferences, mirroring upstream Android's
 * DeviceIdentity.installId().
 */
export class DeviceIdentity {
  private static readonly PREFS: string = 'opendisplay_identity';
  private static readonly KEY_ID: string = 'installId';
  private static cachedId: string = '';

  /**
   * Must be called with a UIAbilityContext (available from EntryAbility or
   * any page via getContext). The first call generates and persists a UUID;
   * every later cold start reuses the same value.
   */
  static async get(context: common.Context): Promise<string> {
    if (DeviceIdentity.cachedId.length > 0) {
      return DeviceIdentity.cachedId;
    }
    try {
      const store = preferences.getPreferencesSync(context, {
        name: DeviceIdentity.PREFS
      });
      const saved = store.getSync(DeviceIdentity.KEY_ID, '') as string;
      if (saved.length > 0) {
        DeviceIdentity.cachedId = saved;
        return saved;
      }
      const fresh = util.generateRandomUUID(true);
      await store.put(DeviceIdentity.KEY_ID, fresh);
      await store.flush();
      DeviceIdentity.cachedId = fresh;
      return fresh;
    } catch (error) {
      // Preferences are unavailable (rare): a per-process id still keeps
      // TXT id == hello.id for this run, which is the correctness requirement.
      DeviceIdentity.cachedId = util.generateRandomUUID(true);
      return DeviceIdentity.cachedId;
    }
  }
}
