/**
 * Localised string lookup.
 *
 * ArkUI resolves `$r(...)` itself, but plenty of strings here are not handed
 * to a component: log lines are built once and stored, state fields are
 * initialised before the first build, and dialog payloads take plain strings.
 * Those all go through `t()` so there is exactly one resolution path.
 *
 * The resource manager is cached from the ability's context rather than taken
 * from the ambient `getContext()` on every call: this is a plain module, not a
 * component, and a string lookup here must not depend on an implicit UI context.
 *
 * Each arity is called separately on purpose. getStringSync validates the
 * argument count against the placeholders in the string, so padding a 1-arg
 * format with undefined raises 9001007 and the text comes back empty.
 *
 * Numbers are stringified before formatting: the resource strings use `%s`
 * everywhere (word order differs per language, so a single placeholder kind is
 * simpler than juggling %d and %f), and passing a number to `%s` throws.
 *
 * Languages: base/element/string.json is English, so any system locale we do
 * not ship (zh_CN, ja_JP, ko_KR) falls back to English by resource matching.
 */
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { resourceManager } from '@kit.LocalizationKit';

const DOMAIN: number = 0xD011;
const TAG: string = 'ODI18n';

let cached: resourceManager.ResourceManager | undefined = undefined;

/** Called once from EntryAbility.onCreate, before any page is built. */
export function initI18n(context: common.UIAbilityContext): void {
  cached = context.resourceManager;
}

function s(v: string | number): string {
  return typeof v === 'number' ? v.toString() : v;
}

export function t(res: Resource, a?: string | number, b?: string | number,
                  c?: string | number, d?: string | number): string {
  const rm: resourceManager.ResourceManager | undefined = cached;
  if (rm === undefined) {
    hilog.error(DOMAIN, TAG, 'no resource manager, id=%{public}d', res.id);
    return '';
  }
  try {
    if (a === undefined) {
      return rm.getStringSync(res.id);
    }
    if (b === undefined) {
      return rm.getStringSync(res.id, s(a));
    }
    if (c === undefined) {
      return rm.getStringSync(res.id, s(a), s(b));
    }
    if (d === undefined) {
      return rm.getStringSync(res.id, s(a), s(b), s(c));
    }
    return rm.getStringSync(res.id, s(a), s(b), s(c), s(d));
  } catch (err) {
    hilog.error(DOMAIN, TAG, 'getStringSync failed, id=%{public}d', res.id);
    return '';
  }
}
