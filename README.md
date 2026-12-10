# WiFiRoam 漫游检测

<img src="AppScope/resources/base/media/app_icon.png" width="96" align="right" alt="icon">

一个 HarmonyOS NEXT 原生应用（ArkTS / ArkUI），用来检测家庭和办公环境里的 Wi-Fi 漫游与信号覆盖：拿着手机走一圈，看清手机在不同路由器、不同频段之间切换得顺不顺，信号覆盖到了哪里。

介绍文章：[WiFiRoam 漫游检测：边走边测，看清 Wi-Fi 漫游与覆盖](https://xymmh.github.io/post/2026-12-10-wifiroam)

<p align="center">
  <img src="docs/screens.jpg" width="640" alt="首页实时连接信息与覆盖地图">
</p>
<p align="center"><sub>左：首页实时连接信息；右：一次监测的覆盖地图与切换记录（IP、SSID、BSSID 等已打码）</sub></p>

## 功能

界面支持简体中文和英文，跟随系统语言（非中文系统显示英文）。

### 实时连接信息
- 当前 Wi-Fi 的 SSID、BSSID、RSSI、频段 / 信道 / 频宽、Wi-Fi 标准（4 / 5 / 6 / 6E / 7）、上下行协商速率、内网 IP 与网关
- 解析 Beacon 中的 HT / VHT / HE / EHT 能力元素判断 Wi-Fi 代际，识别 802.11k / v / r 支持
- 附近 AP 列表（信号、频段、信道），当前连接的 AP 高亮
- 近 2 分钟信号曲线，切换时刻用竖线标出

### 漫游监测
- 点击开始后边走边测，500 ms 轮询，自动记录每一次 AP 切换
- 区分跨 AP 漫游与同 AP 切频，识别乒乓切换
- 通过对网关的 TCP 连通性探测测量每次切换造成的业务中断时长和丢包
- 漫游时震动并在顶部提示

### 覆盖地图
- 监测期间持续定位，把信号强度和切换点画在地图上，弱覆盖区域一眼可见
- 默认叠加全部历史记录，也可单独查看某一次
- 每次监测的切换次数、平均 / 峰值中断、优良覆盖比例
- 导出 CSV

### 公网 IP 打卡
- 本机公网 IPv4 / IPv6、归属地、运营商、AS 号
- 一键生成网络打卡卡片（含所在城市与当前 Wi-Fi 名称），保存到图库或系统分享，可对 IP、门牌、坐标和 Wi-Fi 名称打码

<p align="center">
  <img src="docs/card.jpg" width="560" alt="网络打卡卡片">
</p>

## 隐私

不需要账号。监测记录只保存在手机本地（`filesDir/surveys/*.json`），可在「记录」页随时删除。
唯一的网络请求是公网 IP 查询（ipify、ipwho.is，备用 ipapi.co），以及对网关的连通性探测。

## 工程结构

```
entry/src/main/ets/
├── pages/Index.ets              # 底部页签
├── views/
│   ├── HomeTab.ets              # 首页：IP、监测、当前 Wi-Fi、信号曲线、附近 AP
│   └── RecordsTab.ets           # 记录：覆盖地图、统计、事件列表、导出
├── components/                  # Widgets、RssiChart、ShareCard（打卡卡片）、Logo
├── services/
│   ├── WifiService.ets          # 连接信息、扫描结果、IE 解析（ConnectivityKit）
│   ├── RoamMonitor.ets          # 轮询、事件识别、中断评估、统计
│   ├── Prober.ets               # TCP 连通性探测（NetworkKit socket）
│   ├── IpService.ets            # 公网 IP / 归属地
│   ├── LocationTracker.ets      # 持续定位（LocationKit）
│   └── SurveyStore.ets          # 监测记录本地存储
├── model/                       # Types、Survey
└── utils/                       # Platform（权限、常亮、格式化）、Grip
```

## 权限

| 权限 | 用途 |
|---|---|
| INTERNET / GET_NETWORK_INFO / GET_WIFI_INFO | 网络与 Wi-Fi 信息、公网 IP 查询 |
| APPROXIMATELY_LOCATION / LOCATION（使用期间） | 读取 BSSID 与扫描结果、覆盖地图 |
| VIBRATE | 漫游提示 |
| DETECT_GESTURE | 握姿感知：把悬浮按钮放到拇指够得着的一侧 |

## 构建

- DevEco Studio 6.x，HarmonyOS SDK API 12+（target 26.0.1）
- 签名材料不在仓库里，需要用自己的证书和 Profile 配置签名；地图功能需在 AppGallery Connect 开通 Map Kit，并把 `entry/src/main/module.json5` 里的 `client_id` 换成自己的
- 必须真机运行（模拟器没有 Wi-Fi）

## 限制

- 普通应用不能主动触发 Wi-Fi 扫描，附近 AP 列表依赖系统定期扫描的结果
- 应用切到后台会被系统挂起，监测期间请保持在前台（已设置屏幕常亮）
- 采样间隔 500 ms，中断时长精度约 ±500 ms

经验参考：触发漫游的 RSSI 在 -70 ~ -75 dBm 左右比较健康；启用 802.11r 时二层漫游中断通常 < 100 ms，没有 FT 的 802.1X 网络常见几百毫秒。
