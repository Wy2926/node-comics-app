# 第三方与参考实现

Mangayomi 上游基线采用 Apache-2.0，原始许可见 [LICENSE](LICENSE)，基线见 [UPSTREAM.md](UPSTREAM.md)。

[Google 翻译](https://translate.google.com/)提供浏览器网页文字的在线翻译，适用 [Google 服务条款](https://policies.google.com/terms)。应用不分发 Google 的模型或 SDK。

Android 浏览器通过 [Mozilla Maven](https://maven.mozilla.org/maven2/org/mozilla/geckoview/geckoview/) 引入未修改的 GeckoView（MPL-2.0，版本见 `android/app/build.gradle`；组件许可随 `omni.ja` 分发）。`android/browser/ublock-origin-1.76.4.xpi` 是 [Mozilla Add-ons 原件](https://addons.mozilla.org/firefox/downloads/file/5257481/ublock_origin-1.76.4.xpi)，[对应源码](https://github.com/gorhill/uBlock/tree/1.76.4)，GPL-3.0。

构建校验 XPI 的 SHA-256 后解包，仅在 `background.html` 加载 [NodeLane 站点保护界面适配](android/browser/ublock/nodelane-site.js)（GPL-3.0-or-later）。过滤引擎、列表、扩展设置页及许可文件沿用原件。阅读扩展由项目桥接代码和既有 GPL 阅读脚本生成。更新 XPI 时须复核摘要及站点状态、计数和开关的上游接口。

`assets/nodelane_reader.js` 的图片呈现、Canvas 同级覆盖与视口排序基于 [NodeLane Comics](https://github.com/Wy2926/node-comics) 的 `apps/extension/src/inline/display.ts`、`canvas-display.ts`、`window.ts` 适配，参考提交为 `92f16b548da98431be1607eed57bb561b239156d`。该脚本采用 **GPL-3.0-only**，条款见 [GPL 许可全文](assets/brand/LICENSE-GPL-3.0-only)；不应将它标为 Apache-2.0。分发包含该代码的组合应用需遵循 GPL-3.0-only，保留上游 Apache-2.0 及其他第三方声明。

没有引入同级仓库的运行时路径依赖。图片解码继续使用项目已有的 `image`、Flutter 平台编解码器与 AVIF 支持。网页图片显示从已取得的 SVG 读取根元素的视口属性，使用锁文件中既有的 [Dart XML](https://github.com/renggli/dart-xml)（MIT，Lukas Renggli）。

来源目录截图中的标识来自各网站，[站内作品与详情截图](docs/MOBILE_UI_DESIGN.md#来源与搜索)中的封面和简介来自 FEEL web。第三方作品和商标归各自权利人所有，不随本项目代码许可再授权。

Android 原版 APK 运行使用锁定的 [`m_extension_server` 源码](https://github.com/kodjodevf/m_extension_server/tree/6c48ad82116b64384a977a179334570d0986c498)。`android/mihon/` 是 NodeLane 的构建适配，调整宿主与扩展请求头的优先级；上游代码及各网站 APK 的原有声明保留。

`assets/browser/` 的搜索引擎 Logo 从各家官方站点 favicon 转为 PNG，仅用于识别对应搜索服务；品牌及商标权归各自权利人所有，不属于本项目 Apache-2.0／GPL 代码许可。来源：[Google](https://www.google.com/favicon.ico)、[Bing](https://www.bing.com/sa/simg/favicon-2x.ico)、[百度](https://www.baidu.com/favicon.ico)、[DuckDuckGo](https://duckduckgo.com/favicon.ico)、[Yahoo](https://s.yimg.com/rz/l/favicon.ico)、[搜狗](https://www.sogou.com/favicon.ico)。

来源图块协议参考 `node-comics` 提交 `af3df6ee75276ba1970ba0a7dc22488d54712e18` 的 `images.ts`（SHA-256 `3a7eedd0c9a8fbf1a14e67f89285d71f71dfc2e40d60fa3ce67e66ce0ad92113`）。App 的通用 Dart 置换独立实现，未复制该 GPL TypeScript 文件；具体种子掩码留在独立 GPL 插件仓库。

通用横向条带倒序的余数排列与 GIF 透传行为对照 [Keiyoushi ScrambledImageInterceptor](https://github.com/keiyoushi/extensions-source/blob/b0353107338f4d7eb110a70f0c5ff83f83f75fba/src/zh/jinmantiantang/src/eu/kanade/tachiyomi/extension/zh/jinmantiantang/ScrambledImageInterceptor.kt)（提交 `b0353107338f4d7eb110a70f0c5ff83f83f75fba`，2015 Javier Tomás 与 Keiyoushi/Tachiyomi 贡献者，Apache-2.0）。Dart 像素操作独立实现；网站域名、编号阈值与条带计算留在插件。MD5 与 AES-ECB 复用既有 `crypto`、`encrypt` 依赖，无新增运行库。

官方翻译协议对照 [NodeLane Comics](https://github.com/Wy2926/node-comics) 提交 `74204b088df724797fb95be9302d47104c3ca67e` 的 `apps/extension/src/api.ts`、`translation/channels/adapters/nodelane/` 与 `shared/translation-images/`（**GPL-3.0-only**），并核对服务端 HTTP 契约。Dart 适配器按请求、结果描述及 `NCOT0001` 容器格式独立实现互通；测试 WebP 是自行生成的合成像素，不含第三方漫画素材，也未增加编码器运行时依赖。

送译图片的方向、色彩、首帧、缩放和编码条件对照 NodeLane Comics 浏览器插件 [`aa4c800`](https://github.com/Wy2926/node-comics/tree/aa4c800ce3e9b0f159a81dffb5e008ba8b6551dd) 的 `comics/pages/normalize.ts`、`translation/input/prepare.ts` 和 `shared/translation-images/`（GPL-3.0-only）。App 用既有 `image` 包及平台编解码器独立实现；Android 的 AVIF 取帧复用已随包分发的 GeckoView 图片解码器。

网页归档提取直接使用 [Dart mime](https://pub.dev/packages/mime) 的流式 MIME multipart 解析器，许可为 **BSD-3-Clause**（[源码与许可](https://github.com/dart-lang/tools/tree/main/pkgs/mime)）。该包从既有间接依赖改为显式依赖，版本沿用锁文件；分发时随 Flutter 依赖许可保留原始声明。WebView 归档创建继续使用现有 `flutter_inappwebview`，iOS property-list 解码使用系统 Foundation。

播放器音量使用 [volume_controller](https://pub.dev/packages/volume_controller)，图片加载使用 [extended_image_library](https://pub.dev/packages/extended_image_library) 和 [http_client_helper](https://pub.dev/packages/http_client_helper)，三者均为 **MIT**。测试直接使用的 [path_provider](https://pub.dev/packages/path_provider_platform_interface)、[wakelock_plus](https://pub.dev/packages/wakelock_plus_platform_interface)、[url_launcher](https://pub.dev/packages/url_launcher_platform_interface) 和 [flutter_secure_storage](https://pub.dev/packages/flutter_secure_storage_platform_interface) 平台接口均为 **BSD-3-Clause**；版本见 `pubspec.lock`。

Flutter 界面图标使用已有 [cupertino_icons](https://pub.dev/packages/cupertino_icons)（**MIT**），版本与摘要以 `pubspec.lock` 为准；iOS 原生底栏使用系统 SF Symbols。品牌素材及生成设计图的来源见[品牌说明](docs/design/nodelane-brand-assets.md)与[设计参考](docs/MOBILE_UI_DESIGN.md#设计参考与素材)。
