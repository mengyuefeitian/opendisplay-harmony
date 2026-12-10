import mdns from '@ohos.net.mdns';
import { BusinessError } from '@kit.BasicServicesKit';
import util from '@ohos.util';
import { common } from '@kit.AbilityKit';
import { DeviceIdentity } from './DeviceIdentity';

export interface MdnsProbeState {
  registered: boolean;
  serviceType: string;
  serviceName: string;
  message: string;
}

/**
 * Probe #1: register the real OpenDisplay Bonjour service so a Mac sender
 * can discover this device. TXT values are byte arrays on HarmonyOS, so the
 * strings id/pv are encoded to UTF-8 explicitly.
 */
export class MdnsProbe {
  private service?: mdns.LocalServiceInfo;
  private context?: common.UIAbilityContext;
  private readonly serviceType = '_opensidecar._tcp';

  /**
   * P4: `deviceName` is the user-editable setting restored from upstream
   * (iOS `deviceName` / Android `serviceNameEditor`). Empty keeps the
   * install-id-derived name that was already verified for zero-click
   * auto-connect, so setting a name is the only thing that changes identity.
   */
  async register(context: common.UIAbilityContext, deviceName?: string): Promise<MdnsProbeState> {
    this.context = context;
    const installId = await DeviceIdentity.get(context);
    const custom: string = deviceName ?? '';
    const serviceName = custom.length > 0
      ? `OpenDisplay-${custom}`
      : `OpenDisplay-POC-${installId.substring(0, 8)}`;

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
      return {
        registered: true,
        serviceType: this.service.serviceType,
        serviceName: this.service.serviceName ?? serviceName,
        message: `id=${installId}, pv=3`
      };
    } catch (error) {
      const err = error as BusinessError;
      return {
        registered: false,
        serviceType: this.serviceType,
        serviceName: serviceName,
        message: `code=${err.code}, msg=${err.message}`
      };
    }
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
}
