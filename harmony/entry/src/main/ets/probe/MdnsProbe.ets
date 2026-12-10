import mdns from '@ohos.net.mdns';
import { BusinessError } from '@kit.BasicServicesKit';
import { connection } from '@kit.NetworkKit';
import util from '@ohos.util';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { DeviceIdentity } from './DeviceIdentity';

const DOMAIN: number = 0x4f44;
const TAG: string = 'ODMdns';

/**
 * Let DHCP finish before re-announcing: the A record mDNS publishes has to
 * carry the address the interface ends up with, not the 169.254 placeholder it
 * holds for the first second.
 */
const REREGISTER_DELAY_MS: number = 2500;

export interface MdnsProbeState {
  registered: boolean;
  serviceType: string;
  serviceName: string;
  message: string;
}

/**
 * Registers the real OpenDisplay Bonjour service so a Mac sender can discover
 * this device. TXT values are byte arrays on HarmonyOS, so the strings id/pv
 * are encoded to UTF-8 explicitly.
 */
export class MdnsProbe {
  private service?: mdns.LocalServiceInfo;
  private context?: common.UIAbilityContext;
  private readonly serviceType = '_opensidecar._tcp';

  /** Last name the caller asked for; a re-registration replays it. */
  private deviceName: string = '';
  /** Set by the page so a background re-registration can refresh the UI. */
  onState: (state: MdnsProbeState) => void = (_state: MdnsProbeState): void => {};

  private watching: boolean = false;
  private net?: connection.NetConnection;
  private reregisterTimer: number = -1;

  private readonly onCapsChange = (_info: connection.NetCapabilityInfo): void => {
    this.scheduleReregister('capabilities');
  };
  private readonly onAvailable = (_handle: connection.NetHandle): void => {
    this.scheduleReregister('netAvailable');
  };
  private readonly onLost = (_handle: connection.NetHandle): void => {
    this.scheduleReregister('netLost');
  };

  /**
   * `deviceName` is the user-editable setting restored from upstream
   * (iOS `deviceName` / Android `serviceNameEditor`).
   *
   * A name the user chose is advertised verbatim. PROTOCOL.md 2.1 calls the
   * Bonjour name "a human-readable, user-editable device name" and treats it as
   * display-only; upstream iOS/Android list "iPhone 16 Pro" or "Pixel 9" with no
   * product prefix. The `OpenDisplay-` prefix survives only on the untouched
   * fallback, where the alternative would be a bare install id and the sender's
   * device list would have no readable label at all.
   */
  async register(context: common.UIAbilityContext, deviceName?: string): Promise<MdnsProbeState> {
    this.context = context;
    this.deviceName = deviceName ?? '';
    return this.registerNow();
  }

  private async registerNow(): Promise<MdnsProbeState> {
    const context = this.context;
    if (context === undefined) {
      return {
        registered: false, serviceType: this.serviceType, serviceName: '-',
        message: 'no context'
      };
    }
    const installId = await DeviceIdentity.get(context);
    const custom: string = this.deviceName;
    const serviceName = custom.length > 0
      ? custom
      : `OpenDisplay-POC-${installId.substring(0, 8)}`;

    // See lanReady(): announcing with no interface leaves a half-registered
    // instance behind that we cannot remove, so wait instead of trying.
    if (!this.lanReady()) {
      hilog.info(DOMAIN, TAG, 'no LAN interface, deferring %{public}s', serviceName);
      return {
        registered: false, serviceType: this.serviceType, serviceName: serviceName,
        message: 'no LAN interface'
      };
    }

    const info: mdns.LocalServiceInfo = {
      serviceType: this.serviceType,
      serviceName: serviceName,
      port: 9000,
      serviceAttribute: [
        { key: 'id', value: this.encode(installId) },
        { key: 'pv', value: this.encode('3') }
      ]
    };

    try {
      this.service = await mdns.addLocalService(context, info);
      hilog.info(DOMAIN, TAG, 'add ok: %{public}s', serviceName);
      return {
        registered: true,
        serviceType: this.service.serviceType,
        serviceName: this.service.serviceName ?? serviceName,
        message: `id=${installId}, pv=3`
      };
    } catch (error) {
      const err = error as BusinessError;
      hilog.error(DOMAIN, TAG, 'add failed %{public}s: code=%{public}d msg=%{public}s',
        serviceName, err.code, err.message);
      // addLocalService() registers the instance first and only then tries to
      // announce. When the announce fails (2204009 "Send packet failed") the
      // daemon keeps that instance while the app holds no handle for it, so
      // every retry of the same name reports 2204007 "Service instance
      // duplicated" until the process restarts. Hand the descriptor back in
      // case the daemon can clear it by name.
      try {
        await mdns.removeLocalService(context, info);
        hilog.info(DOMAIN, TAG, 'cleared half-registered instance');
      } catch (removeError) {
        // nothing to clear, or not removable without a service id
      }
      return {
        registered: false,
        serviceType: this.serviceType,
        serviceName: serviceName,
        message: `code=${err.code}, msg=${err.message}`
      };
    }
  }

  /**
   * Re-announce whenever the set of local interfaces changes.
   *
   * `addLocalService()` publishes on the interfaces that exist at that instant
   * and nothing ever re-runs it, so an install that starts with Wi-Fi off — or
   * that later joins another network — stays invisible to Bonjour browsers
   * until the app restarts. From the Mac this reads as "my phone only shows up
   * after I kill the app", and the same gap swallows a DHCP renewal that
   * changes the address, because the published A record is then stale.
   *
   * Re-registering does not disturb a live session: discovery and the TCP
   * connection are independent, and the hello/stream path never touches mDNS.
   */
  startNetworkWatch(context: common.UIAbilityContext): void {
    this.context = context;
    if (this.watching) {
      return;
    }
    try {
      // Events live on a NetConnection object, not on the module namespace.
      // No NetSpecifier: we want every network, cellular included, so that a
      // Wi-Fi drop still triggers a re-announce.
      this.net = connection.createNetConnection();
      this.net.on('netCapabilitiesChange', this.onCapsChange);
      this.net.on('netAvailable', this.onAvailable);
      this.net.on('netLost', this.onLost);
      // on() only attaches handlers; register() is what starts delivery.
      this.net.register((err: BusinessError) => {
        if (err) {
          hilog.error(DOMAIN, TAG, 'net register failed code=%{public}d', err.code);
        }
      });
      this.watching = true;
      hilog.info(DOMAIN, TAG, 'network watch started');
    } catch (error) {
      const err = error as BusinessError;
      hilog.error(DOMAIN, TAG, 'network watch failed code=%{public}d', err.code);
    }
  }

  stopNetworkWatch(): void {
    if (this.reregisterTimer >= 0) {
      clearTimeout(this.reregisterTimer);
      this.reregisterTimer = -1;
    }
    const net = this.net;
    if (!this.watching || net === undefined) {
      return;
    }
    try {
      net.unregister((err: BusinessError) => {
        if (err) {
          hilog.error(DOMAIN, TAG, 'net unregister failed code=%{public}d', err.code);
        }
      });
    } catch (error) {
      // unsubscribing a dead connection is not worth a crash on the way out
    }
    this.net = undefined;
    this.watching = false;
  }

  /**
   * Coalesce a burst of events (bringing Wi-Fi up fires several) into a single
   * re-registration, then wait out DHCP before doing it.
   */
  scheduleReregister(reason: string): void {
    if (this.reregisterTimer >= 0) {
      clearTimeout(this.reregisterTimer);
    }
    this.reregisterTimer = setTimeout(() => {
      this.reregisterTimer = -1;
      this.reregister(reason).catch(() => {
        // the next network event retries
      });
    }, REREGISTER_DELAY_MS);
  }

  /**
   * Remove before adding: addLocalService() rejects a name that is already
   * registered (2204007 "Service instance duplicated"), and the surviving
   * record is exactly the stale one — published on the interfaces that existed
   * before the change, with an A record that no longer resolves.
   */
  private async reregister(reason: string): Promise<void> {
    const removed: string = await this.unregister();
    const state: MdnsProbeState = await this.registerNow();
    hilog.info(DOMAIN, TAG, 're-registered (%{public}s): remove=%{public}s add=%{public}s',
      reason, removed, state.registered ? state.serviceName : state.message);
    this.onState(state);
  }

  /**
   * Force a fresh announcement outside the network watcher. The page calls this
   * when it comes back to the foreground — which is exactly how a user returns
   * from the system settings after turning Wi-Fi on.
   */
  refresh(): void {
    this.scheduleReregister('foreground');
  }

  async unregister(): Promise<string> {
    if (!this.service) return 'not registered';
    try {
      if (this.context) {
        await mdns.removeLocalService(this.context, this.service);
      }
      this.service = undefined;
      return 'unregistered';
    } catch (error) {
      const err = error as BusinessError;
      return `code=${err.code}, msg=${err.message}`;
    }
  }

  private encode(text: string): number[] {
    const bytes = new util.TextEncoder().encodeInto(text);
    return Array.from(bytes);
  }

  /**
   * True when there is an interface a sender on the same LAN could answer on.
   *
   * This is a guard, not a nicety. Calling addLocalService() while only
   * cellular is up does not fail cleanly: the daemon registers the instance,
   * fails to send the announcement (2204009) and keeps the half-registered
   * instance, while the app gets no handle back. Every later add() of that name
   * then reports 2204007 "Service instance duplicated", so the device stays
   * invisible to every Bonjour browser until the app is restarted — which is
   * exactly the "it only shows up in the Mac list after I kill the app"
   * behaviour.
   */
  private lanReady(): boolean {
    try {
      const nets: connection.NetHandle[] = connection.getAllNetsSync();
      for (const handle of nets) {
        const caps: connection.NetCapabilities = connection.getNetCapabilitiesSync(handle);
        for (const bearer of caps.bearerTypes) {
          if (bearer === connection.NetBearType.BEARER_WIFI
            || bearer === connection.NetBearType.BEARER_ETHERNET) {
            return true;
          }
        }
      }
    } catch (error) {
      // Querying capabilities can fail on a freshly booted netmanager; treat it
      // as "not ready" and let the next network event retry.
    }
    return false;
  }
}
