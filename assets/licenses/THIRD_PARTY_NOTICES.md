# 第三方组件

AsterLink Flutter 使用下列开放源代码组件；原作者的版权与许可声明保留。

播放器纹理插件 `media_kit_video 2.0.1` 现保留于 `vendor_plugins/media_kit_video`，MIT 许可及原版权声明随源码保留。Android 尺寸、Surface 生命周期、硬解选择与桌面尺寸补丁见该目录 `ASTERLINK_PATCHES.md`；未更换 libmpv 二进制。

项目原创代码及适用移植实现的 AGPL-3.0 许可见根目录 LICENSE 和 assets/licenses/AsterLink-LICENSE.txt。独立第三方组件仍保留下述各自许可；完整范围与内置 SDK 的组合分发说明见 docs/LICENSING.md。

## Gopeed

Gopeed 1.8.1（GopeedLab 及贡献者），GPL-3.0。完整许可位于 assets/licenses/Gopeed-LICENSE.txt 和 native/gopeed/LICENSE。对应的修改源码、构建脚本、go.mod / go.sum 与依赖源码 native/gopeed/vendor/ 随工程提供；修改记录见 native/README.md。

上游：https://github.com/GopeedLab/gopeed/tree/v1.8.1

## ED2K

Kelpie（XiaoYouChR 及贡献者），MIT，固定 commit `c3c475a917036900d6c6b4c5597f6b896e9ec2d6`，来源：https://github.com/XiaoYouChR/Kelpie 。部分来自 goed2k（monkeyWie，MIT），UPnP 部分来自 Syncthing / Taipei-Torrent，BSD 许可。完整许可和声明见 `Kelpie-LICENSE.txt`、`Kelpie-NOTICE.txt` 和 `Kelpie-UPnP-BSD.txt`；对应生产源码和嵌入补丁保留在 `native/gopeed/internal/ed2kcore/`。内核与原 Gopeed 一起编译，未新增取链接口或外部程序。

分发包含此内核的组合构建时，需保留适用的 GPL 许可与对应源码。签名密钥不属于分发源码。构建产物不进入 Git 历史，但重建所需的内核源码、依赖与修改记录随源码提供。

## LanzouAPI

蓝奏单文件解析参考用户提供的 LanzouAPI 1.3.110，MIT License，Copyright (c) 2018 MHanL。保留完整许可于 assets/licenses/LanzouAPI-LICENSE.txt，协议与页面读取独立移植为 Dart，并适配当前下载节点的确认表单。

上游：https://github.com/hanximeng/LanzouAPI

HTML DOM 解析使用 html 0.15.7 与 csslib 1.0.2，BSD 许可由 Flutter 构建工具收录。应用无需部署或调用该项目的 PHP 服务。

## LanZouCloud-API

蓝奏文件夹的分页字段、响应状态和子目录 DOM 结构参考 LanZouCloud-API，MIT License，Copyright (c) 2019 zaxtyson。完整许可保留于 assets/licenses/LanZouCloud-API-LICENSE.txt。按公开页面数据独立适配为 Dart，加入分页去重、有限重试、取消、缓存限制和持久下载来源刷新，不执行 Python 参考代码或网页脚本。

参考版本：https://github.com/zaxtyson/LanZouCloud-API/tree/3bb917f6baf873d83b1e8e6fb2df74c60c4d8cb3

## BoxPlayer

光鸭云盘与阿里云盘的协议入口和操作流程参考 gaozhangmin/boxplayer，提交 `80d1be6d8a17d8b86327d1146492863ffba872aa`（2026-09-24 取得）。上游使用 GPL-3.0，完整许可保留于 assets/licenses/BoxPlayer-LICENSE.txt。实现适配为本工程的 Dart 连接器，并核对当日官方网页的接口和设备签名协议；未使用上游的私有 OpenAPI 应用密钥。相关来源及移植差异见 docs/CLOUD-PROVIDERS-2026-09-24.md。分发相关衍生实现时应保留适用许可、版权声明和对应源码。

上游：https://github.com/gaozhangmin/boxplayer/tree/80d1be6d8a17d8b86327d1146492863ffba872aa

## OpenList 与网盘 SDK

蓝奏云优享版、腾讯微云和中国联通云盘的协议与操作流程参考 OpenList，固定提交 `893457cd50d954b4a1a81727273b073193b1997d`（2026-09-24 取得）。OpenList 采用 AGPL-3.0，完整许可保留于 assets/licenses/OpenList-LICENSE.txt。相关驱动适配为本工程的 Dart 连接器，新增账号隔离、取消检查、分页完整性校验和本机下载来源恢复；来源和改动记录见 docs/OPENLIST-CLOUDS-SMS-2026-09-24.md。

上游：https://github.com/OpenListTeam/OpenList/tree/893457cd50d954b4a1a81727273b073193b1997d

阿里开放平台播放于 2026-10-29 参照已下载的 AinanPlayer 豆源脚本中公开的授权/取链流程，以 Dart 独立适配 OpenList OAuth 服务和阿里官方开放接口，并核对 OpenList 文档；未打包或执行该第三方脚本，也未引入私有应用密钥。账号隔离、有限重试、取消、独立临时目录与清理适配见 docs/ALIYUN-OPEN-PLAYBACK.md，第三方授权服务的数据处理见 docs/PRIVACY.md。

协议结构和加密参数同时参考以下 Apache-2.0 SDK，原许可随资源保留。本工程没有打包这些 Go SDK 的二进制，也没有调用第三方代理服务。

- foxxorcat/weiyun-sdk-go v0.1.4：https://github.com/foxxorcat/weiyun-sdk-go/tree/v0.1.4；许可 assets/licenses/weiyun-sdk-go-LICENSE.txt。
- OpenListTeam/wopan-sdk-go v0.1.5：https://github.com/OpenListTeam/wopan-sdk-go/tree/v0.1.5；许可 assets/licenses/wopan-sdk-go-LICENSE.txt。
- foxxorcat/mopan-sdk-go v0.1.6：https://github.com/foxxorcat/mopan-sdk-go/tree/v0.1.6；许可 assets/licenses/mopan-sdk-go-LICENSE.txt。

分发包含这些移植实现的版本时，应保留适用的 AGPL、GPL、Apache 许可与对应源码。联通云盘图标来自其官方网页资源，标识权利归服务提供者。

## 友盟 Android SDK

Android 构建内置友盟+移动统计 SDK，通过 Gradle 获取，版本记录在 android/gradle/libs.versions.toml。该 SDK 适用供应商条款，不在项目 AGPL 许可的重新授权范围内。它与 GPL/AGPL 组件的组合分发兼容性需要单独确认；本说明未为上游代码添加许可例外。数据处理与当前默认行为见 docs/PRIVACY.md，供应商政策：https://www.umeng.com/page/policy。

## Flutter 与 Dart 包

液态玻璃的圆角距离、边缘法线与透镜折射算法参考 Kyant0/AndroidLiquidGlass（Backdrop），提交 `65ab177e90e5c1d8c62e70cf7755841982da65f6`，Apache-2.0，Copyright 2025 Kyant。完整许可保留于 assets/licenses/AndroidLiquidGlass-LICENSE.txt。着色器移植为 Flutter GLSL，增加 Impeller/GLES 坐标适配、预乘透明度与三次采样的有限色散；按钮和导航沿用应用现有功能及主题。未打包上游示例 APK、壁纸或 Compose 运行库。

上游：https://github.com/Kyant0/AndroidLiquidGlass/tree/65ab177e90e5c1d8c62e70cf7755841982da65f6

中文文件名称的拼音排序使用 pinyin 3.3.0（https://pub.dev/packages/pinyin/versions/3.3.0，源码 https://github.com/sun-jiao/dart-pinyin），BSD-2-Clause，Copyright (c) 2018, Sky24n。使用内置字库离线转换，支持常见多音字词组和简繁体；保留原始文件名，仅生成排序键。原许可由 Flutter 构建工具收录。

消息公告使用 flutter_markdown_plus 1.0.12（https://github.com/foresightmobile/flutter_markdown_plus）和 markdown 7.3.1（https://github.com/dart-lang/tools/tree/main/pkgs/markdown），BSD 许可随 Flutter 构建收录。独立的公告编辑器内嵌 markdown-it 15.0.2（https://github.com/markdown-it/markdown-it），MIT 许可保留在 HTML 源码中。

Flutter / Dart 保留其 BSD 许可；Cupertino Icons 为 MIT，Material Icons 为 Apache-2.0。Dio、PointyCastle、media_kit、flutter_inappwebview、flutter_secure_storage、文件选择/打开/分享、托盘及窗口插件等的准确版本记录于 pubspec.lock。其许可由 Flutter 收集并随构建保留；0.3.31 暂时移除应用内的“开源许可”菜单入口。

Windows 文件拖拽使用 desktop_drop 0.8.4（MixinNetwork，Apache-2.0），来源：https://pub.dev/packages/desktop_drop/versions/0.8.4。Dart 与 Windows 源码、原许可保留于 vendor_plugins/desktop_drop；长路径缓冲区、复制语义和生命周期补丁见该目录的 ASTERLINK_PATCHES.md。

vendor_plugins/ 中保留三项插件及 media_kit 的源码和原许可。Android media 插件使用当前 AGP 与 compileSdk，依赖下载先尝试 GitHub，再使用加速地址，并保留固定校验、超时和临时文件处理；改动记录见 vendor_plugins/media_kit_libs_android_video/ASTERLINK_PATCHES.md。media_kit 1.2.6 补充读取 libmpv 的 demux-rotation 字段，改动与上游来源记录在 vendor_plugins/media_kit/ASTERLINK_PATCHES.md，MIT 许可保留在同目录 LICENSE。上述补丁不更换媒体 native 库。

## 媒体 native 组件

Android 使用 libmpv-android-video-build v1.1.7 的 default 构建；构建项目的原许可见 assets/licenses/media-native-build-LICENSE.txt。上游构建配置禁用 GPL flavor，保留 mpv、FFmpeg 和各依赖自身的适用许可。精确的构建脚本、依赖版本和补丁归档在 native/third_party/libmpv-android-build-v1.1.7.zip。

构建源码：https://github.com/media-kit/libmpv-android-video-build/tree/v1.1.7
mpv：https://github.com/mpv-player/mpv
FFmpeg：https://github.com/FFmpeg/FFmpeg

Windows x64 默认提供 media-kit 20241021 精简构建；用户可在播放器组件设置中下载 zhongfly/mpv-winbuild 的 20261108 基础 x86-64 完整构建，增加 FFmpeg PGS 图形字幕解码器。ANGLE 保持 v1.0.1。固定压缩包在 native/third_party，避免滚动发布删除后无法下载；组件与解压工具均校验 SHA-256。解压工具为未修改的 7-Zip Extra 26.01，许可见 7-Zip-Extra-NOTICES.txt。来源、GPL 许可说明见 Windows-x64-media-NOTICES.txt 和 Windows-x64-mpv-Copyright.txt，升级记录见 vendor_plugins/media_kit_libs_windows_video/ASTERLINK_PATCHES.md。

Windows x64 mpv 构建源码：https://github.com/zhongfly/mpv-winbuild/tree/37b83557ec1cb08a241defc77f60cb151f7b314c
ANGLE 构建源码：https://github.com/alexmercerind/flutter-windows-ANGLE-OpenGL-ES/tree/v1.0.1

Windows ARM64 构建使用 shinchiro/mpv-winbuild-cmake 的 20261021 ARM64 libmpv，以及 Electron 32.3.3 发布包中的 ARM64 ANGLE、Direct3D 编译器、Vulkan loader 和 SwiftShader；不运行或嵌入 Electron。来源、固定校验值和许可见 Windows-ARM64-media-NOTICES.txt；完整 Electron/Chromium 组件许可随 Windows 安装目录的 licenses 文件夹分发。Android 与 Windows ARM64 的媒体库版本保持原有固定版本。

## Android NDK / Jetpack

设备互联的 Android 离线扫码使用 ZXing Android Embedded 4.3.0（https://github.com/journeyapps/zxing-android-embedded）及 ZXing Core 3.4.1（https://github.com/zxing/zxing），均为 Apache-2.0；完整许可位于 assets/licenses/ZXing-LICENSE.txt。

解析页二维码图片识别使用纯 Dart ZXing 移植 zxing_lib 1.1.4（https://github.com/shirne/zxing-dart）及其字符集依赖 charset 2.0.1（https://github.com/shirne/charset-dart），均为 Apache-2.0；完整许可位于 assets/licenses/ZXing-LICENSE.txt。解码在本机后台线程执行；手机相机扫码复用 Android ZXing 和 iOS AVFoundation。

Gopeed AAR 附带 NDK 28.2.13676358 的 libc++_shared.so。LLVM 及附带组件的完整 NOTICE 位于 assets/licenses/android-ndk-NOTICE.txt，也保留在 AAR 的 META-INF/licenses/ 中。Android / Jetpack 组件保留各自的 Apache-2.0 等许可，具体依赖声明见 android/app/build.gradle.kts 与各插件构建文件。

## 字幕字体

播放器优先使用设备已有的中文字库。系统缺少可用中文字库时，按需下载并缓存 Noto Sans SC Regular，来自 notofonts/noto-cjk 的 Sans/SubsetOTF/SC/NotoSansSC-Regular.otf，固定于 Sans2.004 对应提交 523d033d6cb47f4a80c58a35753646f5c3608a78。使用 SIL Open Font License 1.1，完整许可位于 assets/licenses/NotoSansCJK-OFL.txt。备用字体仅供原生字幕渲染使用，没有改动原始字体；安装包不再附带这份完整字库。

上游：https://github.com/notofonts/noto-cjk

字体 SHA-256：faa6c9df652116dde789d351359f3d7e5d2285a2b2a1f04a2d7244df706d5ea9

## 文本预览

代码高亮使用 re_highlight 0.0.3（Reqable，MIT），源码：https://github.com/reqable/re-highlight；完整许可见 re_highlight-LICENSE.txt。中文 GBK 解码使用未修改的 enough_convert 1.7.1（MPL-2.0），对应源码：https://pub.dev/packages/enough_convert/versions/1.7.1；完整许可见 enough_convert-LICENSE.txt。脚本仅作为文本显示，不执行。

## 本地文档预览

PDF 阅读使用 Mozilla PDF.js 6.5.438 的 `pdfjs-dist` legacy build，来源：https://github.com/mozilla/pdf.js；原始 npm 包：https://registry.npmjs.org/pdfjs-dist/-/pdfjs-dist-6.5.438.tgz。Apache-2.0 许可全文保留于 PDF.js-LICENSE.txt。未修改上游压缩脚本；配套 CMaps、标准字体、OpenJPEG/QCMS/WASM 和非 WASM 解码回退资源保留原许可于 assets/documents/vendor/cmaps、standard_fonts 和 wasm，其中包含 Foxit/BSD 等独立声明。未打包 QuickJS 文档脚本运行库。

DOCX 阅读使用 docx-preview 0.4.1（https://github.com/VolodymyrBaydalka/docxjs，Apache-2.0），原许可见 docx-preview-LICENSE.txt；ZIP 读取使用 JSZip 3.10.1（https://github.com/Stuk/jszip，双许可 MIT 或 GPL-3.0-or-later，此处采用 MIT），完整双许可声明见 JSZip-LICENSE.txt。未修改上游渲染脚本，应用自有适宽样式、下载接入和禁用 HTML altChunks 设置保存在 assets/documents/viewer.mjs 与 viewer.css。

表格阅读使用 SheetJS Community Edition 0.20.3，来源：https://git.sheetjs.com/sheetjs/sheetjs，固定脚本：https://cdn.sheetjs.com/xlsx-0.20.3/package/dist/xlsx.full.min.js。Apache-2.0 许可见 SheetJS-LICENSE.txt；使用官方发布版本，未采用 npm 上旧版的 xlsx 包。应用自有 worker 和分页显示不执行宏或公式。

PPTX 阅读使用 meshesha/PPTXjs 的 @meshesha/pptxjs 2.0.0，来源：https://github.com/meshesha/PPTXjs；MIT 许可见 PPTXjs-LICENSE.txt。未修改上游 UMD 阅读构建；其内置 fflate 0.8.2（https://github.com/101arrowz/fflate）的 MIT 版权声明另保留于 fflate-LICENSE.txt。应用只接入幻灯片阅读，不加载编辑和导出模块。

安装包中各固定脚本、字体、解码资源的路径、大小和 SHA-256 见 assets/documents/vendor/manifest.json。PDF.js、docx-preview、JSZip 和 PPTXjs 的下载包核对 npm 发布的 integrity；SheetJS 的固定文件核对 manifest 哈希。对应自有 HTML/CSS/JavaScript 的修改按本项目许可提供，第三方组件沿用各自原许可。

## 远程来源脚本运行时

后台下发搜索模块中的 JMESPath 使用 jmespath.js 0.16.0（https://github.com/jmespath/jmespath.js），Apache License 2.0。仅调整模块导出以适配受限的 ES 模块运行时；完整许可见 JMESPath-LICENSE.txt。

远程来源接入包使用 QuickJS-NG 0.14.0，官方固定版本为 https://github.com/quickjs-ng/quickjs/tree/v0.14.0，采用 MIT 许可。原始源码保留在 vendor_plugins/asterlink_js/src/quickjs，未修改上游引擎文件；来源与 SHA-256 清单见该插件的 UPSTREAM.md 和 UPSTREAM-SHA256.json。完整许可见 QuickJS-NG-LICENSE.txt。

应用通过自有 FFI 桥执行已验签的来源模块，未链接 quickjs-libc 或开放进程、本机文件及原生模块加载。后台测试运行时复用同一份引擎和 Dart 宿主代码。HTML 提取使用既有 html / csslib，字符集处理使用前述 enough_convert，其许可继续适用。

## 图标

局域网网页互传使用 Tabler Icons 3.35.0 的 file、file-upload、folder 和 chevron-right 轮廓图标，来源：https://github.com/tabler/tabler-icons/tree/v3.35.0。图标以 SVG 内嵌于本地网页，未引入网络运行依赖；MIT 许可及 Copyright (c) 2020-2025 Paweł Kuna 保留于 assets/licenses/Tabler-Icons-LICENSE.txt。

PikPak 接口参考 piko（https://github.com/NihilDigit/piko）使用的 pikpak-kotlin SDK，移植认证、文件、分享和上传协议；SDK 源码：https://github.com/NihilDigit/pikpak-kotlin/tree/6e1e54869acc284a6f253cdcaf7963c082d4f490，MIT 许可见 pikpak-kotlin-LICENSE.txt。

PikPak 图标裁切自 OpenList 文档中的官方页面截图：https://github.com/OpenListTeam/docs/blob/main/docs/.vuepress/public/img/drivers/pikpak.png；标识权利归 PikPak 所有。

各网盘标识来自用户提供的原工程与参考资源，归相应服务提供者所有，不代表官方客户端或合作关系。文析助手自 0.3.30 起采用用户提供的 `UI/图标.jpeg` 云朵、文档、放大镜与下载箭头图案，按平台生成透明边缘、压缩尺寸、自适应及单色主题资源；原始图片保留在工程中。界面测试使用本机字体生成图片，源码和应用不打包 Windows 系统字体文件。

0.3.14 曾采用用户提供的 `UI/图标.zip`；0.3.19 按用户新要求重绘为链环、云朵、下载托盘和人物轮廓，保存于 `assets/navigation/` 并按主题着色。SVG 渲染使用 flutter_svg 2.3.0 及 vector_graphics，相关包的许可由 Flutter 构建工具收录到应用许可列表。

## FTP 与 SMB

FTP 使用 ftpconnect 2.0.10（MIT，Copyright 2020 Salim Lachdhaf），来源 https://pub.dev/packages/ftpconnect/versions/2.0.10 ，上游 https://github.com/salim-lachdhaf/dartFTP 。完整许可位于 assets/licenses/ftpconnect-LICENSE.txt 与 vendor_plugins/ftpconnect/LICENSE。

SMB 使用 smb_connect 0.0.9（Apache-2.0），来源 https://pub.dev/packages/smb_connect/versions/0.0.9 ，上游 https://github.com/vadia/smb_connect 。完整许可位于 assets/licenses/smb_connect-LICENSE.txt 与 vendor_plugins/smb_connect/LICENSE。两者的修改源码随仓库分发，修改说明见各目录 ASTERLINK_PATCHES.md。


## 本地原生崩溃采集

Android 使用 iqiyi/xCrash 3.1.0，固定提交 `16dff882f9967f58e9415808456492fcf8cb20bf`，来源 https://github.com/iqiyi/xCrash 。MIT 及内含组件许可完整保留在 xCrash-LICENSE.txt 与 vendor_plugins/xcrash/LICENSE；本地修改见 vendor_plugins/xcrash/ASTERLINK_PATCHES.md。仅本地捕获，不接入上传服务。

iOS 使用 microsoft/PLCrashReporter 1.12.2，来源 https://github.com/microsoft/plcrashreporter/tree/1.12.2 。MIT 及内含组件许可见 PLCrashReporter-LICENSE.txt；未修改上游实现，自有桥接和保留策略位于 ios/Runner/AppleDiagnostics.m。
