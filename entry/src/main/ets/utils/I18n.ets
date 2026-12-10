import { i18n } from '@kit.LocalizationKit';

/**
 * 界面语言：系统（或本应用单独设置的）语言是中文时用中文，其余一律英文。
 * 在模块加载时确定一次；系统切换语言后重新打开应用生效。
 */
function detectZh(): boolean {
  try {
    const lang = i18n.System.getAppPreferredLanguage();
    if (lang.length > 0) {
      return lang.toLowerCase().startsWith('zh');
    }
  } catch (e) {
    // 低版本系统没有应用偏好语言，退回系统语言
  }
  try {
    return i18n.System.getSystemLanguage().toLowerCase().startsWith('zh');
  } catch (e) {
    return true;
  }
}

const ZH: boolean = detectZh();

export function isZh(): boolean {
  return ZH;
}

/** 中英文案二选一：T('中文', 'English') */
export function T(zh: string, en: string): string {
  return ZH ? zh : en;
}

/** 英文复数：plural(2, 'switch', 'switches') → '2 switches' */
export function plural(n: number, one: string, many: string): string {
  return `${n} ${n === 1 ? one : many}`;
}
