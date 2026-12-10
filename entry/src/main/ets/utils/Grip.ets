import { motion } from '@kit.MultimodalAwarenessKit';

/**
 * 握姿感知：判断用户用哪只手拿手机，用来把悬浮按钮放到拇指够得着的一侧。
 * 优先用握持手检测（API 20+），不支持时退回到操作手检测（API 15+）；
 * 都不支持的设备保持默认（右下角）。双手握持 / 未握持时不改变位置，避免按钮来回跳。
 */
export class GripWatcher {
  private onSide: (left: boolean) => void;
  private holding: boolean = false;
  private operating: boolean = false;

  private holdCb = (s: motion.HoldingHandStatus) => {
    if (s === motion.HoldingHandStatus.LEFT_HAND_HELD) {
      this.onSide(true);
    } else if (s === motion.HoldingHandStatus.RIGHT_HAND_HELD) {
      this.onSide(false);
    }
  };

  private operateCb = (s: motion.OperatingHandStatus) => {
    if (s === motion.OperatingHandStatus.LEFT_HAND_OPERATED) {
      this.onSide(true);
    } else if (s === motion.OperatingHandStatus.RIGHT_HAND_OPERATED) {
      this.onSide(false);
    }
  };

  constructor(onSide: (left: boolean) => void) {
    this.onSide = onSide;
  }

  start(): void {
    try {
      motion.on('holdingHandChanged', this.holdCb);
      this.holding = true;
      return;
    } catch (e) {
      this.holding = false;
    }
    try {
      motion.on('operatingHandChanged', this.operateCb);
      this.operating = true;
      this.operateCb(motion.getRecentOperatingHandStatus());
    } catch (e) {
      this.operating = false;
    }
  }

  stop(): void {
    try {
      if (this.holding) {
        motion.off('holdingHandChanged', this.holdCb);
      }
      if (this.operating) {
        motion.off('operatingHandChanged', this.operateCb);
      }
    } catch (e) {
      // 忽略
    }
    this.holding = false;
    this.operating = false;
  }
}
