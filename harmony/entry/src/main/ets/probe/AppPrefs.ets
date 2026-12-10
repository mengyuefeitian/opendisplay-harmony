import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

/**
 * The receiver's own settings.
 *
 * Keys and meaning mirror upstream Android/.../ui/AppPrefs.kt, whose header
 * says "same keys and meaning as the iOS app's @AppStorage". The original POC
 * had NO settings store at all — its "设置与诊断" sheet was a read-only
 * diagnostics panel (README 16.4). This is the minimum set restored:
 *   deviceName          -> mDNS service name + hello.device
 *   showAnalytics        -> performance overlay (the sender's `ping` counters)
 *   hasConnectedBefore   -> onboarding state
 *   onboardingDismissed  -> onboarding state
 *   rateAppTapped        -> About/rating state
 *
 * `metalRenderer` (iOS) is platform-specific and intentionally absent.
 */
export interface AppSettings {
  deviceName: string;
  showAnalytics: boolean;
  hasConnectedBefore: boolean;
  onboardingDismissed: boolean;
  rateAppTapped: boolean;
}

export class AppPrefs {
  /** Upstream AppPrefs.FILE is "settings"; keep the same store name. */
  private static readonly PREFS: string = 'settings';
  private static readonly KEY_DEVICE_NAME: string = 'deviceName';
  private static readonly KEY_SHOW_ANALYTICS: string = 'showAnalytics';
  private static readonly KEY_HAS_CONNECTED: string = 'hasConnectedBefore';
  private static readonly KEY_ONBOARDING: string = 'onboardingDismissed';
  private static readonly KEY_RATE: string = 'rateAppTapped';
  private static readonly DEFAULT_DEVICE: string = 'HarmonyOS';

  /**
   * An empty deviceName means "not customised": the mDNS name keeps using the
   * install-id-derived form that was already verified for zero-click
   * auto-connect, and hello.device falls back to DEFAULT_DEVICE. Setting a
   * name is the only thing that changes the advertised identity.
   */
  static defaults(): AppSettings {
    return {
      deviceName: '',
      showAnalytics: false,
      hasConnectedBefore: false,
      onboardingDismissed: false,
      rateAppTapped: false
    };
  }

  static load(context: common.Context): AppSettings {
    const d: AppSettings = AppPrefs.defaults();
    try {
      const store = preferences.getPreferencesSync(context, { name: AppPrefs.PREFS });
      const name: string = store.getSync(AppPrefs.KEY_DEVICE_NAME, '') as string;
      d.deviceName = name.length > 0 ? name : AppPrefs.DEFAULT_DEVICE;
      d.showAnalytics = store.getSync(AppPrefs.KEY_SHOW_ANALYTICS, false) as boolean;
      d.hasConnectedBefore = store.getSync(AppPrefs.KEY_HAS_CONNECTED, false) as boolean;
      d.onboardingDismissed = store.getSync(AppPrefs.KEY_ONBOARDING, false) as boolean;
      d.rateAppTapped = store.getSync(AppPrefs.KEY_RATE, false) as boolean;
    } catch (error) {
      // preferences unavailable: keep defaults for this run
    }
    return d;
  }

  static save(context: common.Context, s: AppSettings): void {
    try {
      const store = preferences.getPreferencesSync(context, { name: AppPrefs.PREFS });
      store.putSync(AppPrefs.KEY_DEVICE_NAME, s.deviceName);
      store.putSync(AppPrefs.KEY_SHOW_ANALYTICS, s.showAnalytics);
      store.putSync(AppPrefs.KEY_HAS_CONNECTED, s.hasConnectedBefore);
      store.putSync(AppPrefs.KEY_ONBOARDING, s.onboardingDismissed);
      store.putSync(AppPrefs.KEY_RATE, s.rateAppTapped);
      store.flush();
    } catch (error) {
      // best effort, same as recent-hosts persistence
    }
  }

  /** Sanitise user input: Bonjour names are short and must not contain dots.
   *  An empty result means "not customised" (keep the id-derived name). */
  static normaliseName(raw: string): string {
    const trimmed: string = raw.trim();
    let out: string = '';
    for (let i = 0; i < trimmed.length && out.length < 32; i++) {
      out += trimmed[i] === '.' ? '-' : trimmed[i];
    }
    return out;
  }
}
