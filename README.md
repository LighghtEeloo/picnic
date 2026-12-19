<p align="center">
  <img src="Assets/AppIcon.svg" width="96" height="96" alt="Picnic 图标">
</p>

<h1 align="center">Picnic</h1>

<p align="center">
  在 Mac 上对照纸质日漫读日文，点一句看一句中文。<br>
  连接相机或打开图片，手动选取要翻译的书页，支持字词注音、键盘阅读与本机日语朗读。
</p>

<p align="center">
  <a href="https://github.com/LighghtEeloo/picnic/releases/latest"><img src="https://img.shields.io/github/v/release/LighghtEeloo/picnic?color=C94929&label=Release" alt="Release"></a>
  <a href="https://github.com/LighghtEeloo/picnic/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/LighghtEeloo/picnic/ci.yml?branch=main&label=CI" alt="CI"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-informational" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Swift-6-F05138" alt="Swift 6">
  <a href="LICENSE-MIT"><img src="https://img.shields.io/badge/License-MIT%20%2F%20Apache--2.0-blue" alt="License: MIT / Apache-2.0"></a>
</p>

<p align="center">
  <img src="Assets/Preview.png" alt="Picnic 阅读界面预览" width="100%">
</p>

## 安装

需要 macOS 14+（支持 Apple Silicon 与 Intel Mac）。试读与本机朗读无需登录。送译前按 ⌘, 选择自己的翻译程序，或使用已登录的 Antigravity（`agy`）、Codex（`codex`）或 Claude Code（`claude`）。

### Homebrew（推荐）

```sh
brew install --cask lighghteeloo/tap/picnic
```

后续更新：

```sh
brew upgrade --cask lighghteeloo/tap/picnic
```

普通升级保留设置、本机书页和 VOICEVOX 缓存。卸载或重装时请留意 [`--zap`](https://docs.brew.sh/Manpage)：
当前 Picnic Cask 会把书页和引擎目录一起移到废纸篓。要保留书页，请勿使用此选项。

### Nix

```sh
# 直接运行
nix run github:LighghtEeloo/picnic

# 安装到当前 profile
nix profile install github:LighghtEeloo/picnic
```

在 `nix-darwin` 或 Home Manager 中，可将 `github:LighghtEeloo/picnic` 加入 flake inputs，并把 `inputs.picnic.packages.${pkgs.system}.default` 添加到 `environment.systemPackages` 或 `home.packages`。该 flake 直接拉取官方签名并公证的 Release 压缩包，保留 Developer ID 签名与票据。

### GitHub Releases

从 [Releases](https://github.com/LighghtEeloo/picnic/releases/latest) 下载 `Picnic-<version>.zip`，解压后将 `Picnic.app` 拖入「应用程序」文件夹即可使用。

### 从源码构建

从源码构建需要 Swift 6：

```sh
./build.sh
open .build/Picnic.app
```

用打包好的 App 测相机，不要直接 `swift run`，相机用途说明在 App 的 `Info.plist` 中。`./build.sh` 会自动使用本机可用的 `Developer ID Application` 证书配合 Hardened Runtime 与 `Picnic.entitlements` 签名；未安装开发者证书或指定 `SIGN_IDENTITY=-` 时退回 ad-hoc 签名。需要 Universal 构建或发布公证包时，可执行 `UNIVERSAL=1 ./build.sh` 或 `NOTARY_PROFILE=<profile> ./scripts/release.sh`。

## 试读

1. 首次启动直接进入「设置页」。可以用《夏日绕行》参考图试调注音、字号、筛选和阅读顺序，不请求相机权限，不调用模型。第一次点「连接相机」时才会看到 macOS 权限提示，允许后直接取景，不再弹设备选择窗口。首次优先使用 Aurora，否则用系统默认或唯一可用的相机。已授权后，启动时默认恢复上次的设备和旋转方向。相机旁的下拉箭头可以切换设备，或关闭「启动时自动预览」。
2. 核对顶部设备名和画面，也可以用 ⌘O 打开图片。取景时可旋转、放大检查小字、拖动重画选区。三分网格随选区移动，双页另有黄色书脊中线；可用「参考线」开关隐藏。相机离线或重名时不会自动换镜头，请重试或用下拉菜单选择。若之前拒绝了权限，请在「系统设置 → 隐私与安全性 → 相机」里允许 Picnic。
3. 尚未配置翻译服务时，按空格先打开[翻译设置](#翻译设置)。配置好后，按一次空格进入「送译预览」，核对静态图和送译去向。**再按一次空格**或点「确认并送译」才将图和翻译指令交给本机所选 CLI，可能经由对应云端处理并消耗额度。长按不会跳过预览；按 Esc 返回，不发送。框外像素和参考线不上传。**同一次阅读里，取景与翻译设置不变时后续翻译无需再次确认。** 旋转、改选区、换页侧、换设备或修改翻译设置后重新确认。
4. 原文、两种读音、中文和台词位置随同一次请求返回，选句看译文不发新请求。按空格开始连读，读完再按一次准备下一页。也可以随时按 **N** 或点「继续翻译下一页」回到相机取景，未连接相机则选择下一张图片。此时不发送图片。「上次取景」可回看前一次定格。点「重译本页」会再次发送定格图；回看本机书页时也可这样重译，使用保存的图片和当前设置，仍需先确认。⌘. 停止当前请求；可重试，已提交的请求仍可能计费。
5. 「结束阅读」关闭相机，清除当前画面和送译确认，直接回到设置页，不删除已保存的书页。外部服务的留存由其自行管理。

台词框通过引导线连到书页两侧的日文，点框或原句选中台词。**只显示选中句的中文**，换句自动收起上一句，再点原句取消选中。大小 A 调字号，放大镜调书页大小，⌘B 切换标注。位置缺失或无效的句子收在「未定位」里。

不自动翻页、不启动备用服务。每次翻译新建独立的临时工作目录。三种内置服务使用独立会话，禁用或拒绝工具、文件、终端与权限请求。自定义程序自行决定如何处理数据。当前「局部」为单独翻译所选区域，不会自动合并回整页；暂不跨页记忆译名。

## 设置存放位置

同一 macOS 用户的各个 Picnic 安装共用一份设置，更新或移动应用不必重设。macOS 将翻译、朗读、阅读显示、参考线、相机选择和各设备方向保存在 `~/Library/Preferences/io.github.lighghteeloo.picnic.settings.plist`。首次启动时自动导入已有设置，优先保留新版的选择，旧文件不删除。

## 筛选与切换书页

点书页上方的「筛选」，可多选对白、独白、旁白和音效，也可一键「只看对白」或「全部显示」。标注、引导线、未定位句子和编号一起更新。筛选不重译。隐藏当前句也会隐藏它的译文。

点左上角「新翻译」或时间下拉框，选择一条时间即可在原位回看该翻译版本，最新的在前。回看不调用模型，按空格不会误发；需要重译时点「重译本页」，用保存的 `page.png`、当前翻译设置和阅读顺序进入送译预览，确认后才发送。完成后新增一个版本，旧版本仍可回看。选择第一项「新翻译」回到相机取景；没连接相机时回到设置页。原本已开启的相机在回看时仍开启，可点「结束阅读」关闭。

点保存时间旁的小废纸篓，再选「将本页移到废纸篓」，即可移走当前翻译版本。同一张图片还有别的版本时只移走该版本；删除最后一个版本时，整张图片文件夹一起移走。导入的原图不受影响。误删时可在访达的废纸篓中放回。

完整翻译后保存在 `~/Library/Application Support/Picnic/Pages/<图片哈希>/`：`page.png` 是实际送出的选区，同一张图片的多个翻译版本共用这一份图片；`translations/<完成时间>_<后缀>.json` 是各自的版本，包含范围、原文、读音、中文、类型和位置。无字页也保存。旧版按次保存的文件夹会在读取时自动归并到同一结构。设置页参考图、仅预览、取消和不完整的请求不保存。点下拉菜单末尾的「打开存储位置」在访达里查看或移走文件，回到应用时列表会刷新。

## 键盘阅读

在设置页的参考图上就能试读，不用连接相机。底栏会提示空格当前的作用。

| 按键 | 操作 |
| --- | --- |
| 空格 | 没选句就从头连读。选中句没听完就接着读，听完就从下句连读。连读时暂停或继续，读到页末后准备下一页。 |
| N | 继续翻译下一页，不用等连读结束。回看旧页时也可用。 |
| ↓ / ↑ | 按当前阅读顺序选下一句 / 上一句，**跳过被筛掉的台词**。第一次按 ↓ 从首句开始，按 ↑ 从末句开始。 |
| Enter | 取消选中，再按一次重新选中原句。收起译文后仍可用 ↑↓ 接着读。 |
| R / ⇧R | 朗读或重听当前句 / 只把这一次读慢。 |
| E / S | 朗读本页，再按 E 暂停或继续，按 S 停止。 |
| ← / → | 按保存时间查看更早 / 更新的本机书页，不重新送译。从设置页或相机取景按 ← 可打开最近一页。 |
| Tab | 切换沉浸阅读，收起工具栏后仍可选句、看中文和翻页。按 Tab 或 Esc 退出。 |

选中的台词卡、引导线和气泡会一起高亮。如果当前句被筛掉，Enter 不会选中它；按 ↑ 或 ↓ 会从原位置继续找可见的台词。读到首尾时停在原处，不自动翻页。

## 听日语原文

点台词卡外侧的喇叭听日文，再点停止。点另一句立即换句。朗读时只显示当前句的中文，声音只读日文。台词里的英文片段按翻译时给出的片假名读音朗读，例如 NIRVANA 读作ニルヴァーナ，不再逐个字母拼读；没有该读音的旧书页保留原文。默认使用 macOS 的本机日语语音，不需要翻译服务。
可以在设置页用第三句「次の駅で降りようか。」试听，也可以直接读已保存的书页。

按 **E** 从选中句开始连读，未选句时从头读。也可在工具栏和「阅读」菜单里点「朗读本页」。↑↓ 可以跳句。连读遵循当前的阅读顺序和筛选，读到页末停止。
默认不连读音效，仍可单句点读。点朗读按钮旁的下拉箭头，可以从头朗读、试听日语音色、调节语速和停顿，或开启每句读两遍。
打开「聚焦后自动朗读」，点击气泡或台词卡、用 ↑↓ 选句或按 Enter 重新选中时，就会自动读出这一句。悬停和取消选中不触发朗读。
不论自动朗读还是手动点读，读完前按空格都不会从头重播。开启「每句读两遍」时，第一遍听完后按空格只补第二遍。想重听随时按 R。
句间停顿可调 0–2 秒，1 秒以内可按 0.05 秒微调。设为 0 时不额外等待。
VOICEVOX 边读边合成下一条可读台词，不提前显示它的译文。停顿结束时若声音还没准备好，只等剩余的合成时间。

「优先使用台词注音」默认开启，使用已对齐的平假名和英文片段的片假名读音，缺失处读原文。即使屏幕显示罗马音或关闭注音，朗读也优先用这些读音。
如果没有日语声音，请在 macOS「系统设置 → 辅助功能」中下载日语系统声音。

### 安装和卸载 VOICEVOX

想换角色和说话风格，打开菜单「阅读 → 朗读设置…」，或点「朗读本页」旁的下拉箭头。点「安装 VOICEVOX…」先看空间和[使用条款](https://voicevox.hiroshiba.jp/term/)，**确认安装**后才下载[官方引擎和音色](https://github.com/VOICEVOX/voicevox_engine/releases/tag/0.26.2)，不装编辑器。

下载约 1.99 GB，安装后约占 2.25 GB（Intel Mac 约 2.27 GB）。安装前至少留出 **5 GB**。可以中途取消，收起面板不会中断安装。
装好后返回朗读设置，选择音色并试听。合成在本机完成，随时可切回系统语音。

VOICEVOX 在加载音色或朗读时按需启动。停读、翻页或收起设置后仍可复用；想释放内存，切回系统语音或点「结束阅读」即可。
关闭阅读窗口或正常退出 Picnic（⌘Q）也会关闭它，不用卸载。

引擎放在 `~/Library/Caches/Picnic/VOICEVOX/`。点「管理 VOICEVOX → 卸载…」只移除 Picnic 管理的副本，保留本机书页和其他安装。若系统清理了缓存，需重新确认安装。

## 阅读顺序

点顶部「阅读顺序」可分别选择**页面顺序**和**台词顺序**，默认都从右往左。双页先读完右页，再读左页。页内先上后下，同排先读右格再读左格，格内并排气泡也是先右后左。单页和局部不受页面顺序影响。点「恢复日漫默认」可一键还原。

台词卡边缘的数字是当前筛选下的阅读序号。改方向立即在本地重排，保留当前选中句，不额外调用模型。下次送译也会使用所选顺序。两项偏好会自动保存。

## 字词注音

在书页上方的「注音」里切换。**平假名**只标在对应的汉字或汉字组合上方，例如「今日」整体标「きょう」，「帰ろう」只在「帰」上标「かえ」。**罗马音**按词标在原文上方，助词也有读音。选「关闭」只看原文。

注音只出现在台词卡里，不覆盖书页。点台词卡或原图上的框仍可展开中文。切换注音不重发图片；某句读音缺失或无法对齐时仍显示原文。

## 翻译设置

点击左上角的翻译设置按钮。首次使用默认选中排在首位的「自定义命令」，更新后沿用已保存的选择。各项分别记住路径、参数和超时。

- **自定义命令**：点「选择…」指定可信的本机可执行文件。尚未配置时，尝试翻译会打开设置，保留选区。程序从标准输入读取一行 JSON（`pngBase64` 为 Base64 编码的 PNG，`prompt` 为翻译指令），按指令逐行向标准输出写入 JSON，成功后以状态码 0 退出。参见[命令接口](IMPLEMENTATION.md#翻译-agent)。
- **Antigravity (`agy`)** 通过 `agy acp` 会话设置模型和档位。点 ↻ 只建空会话，不发图。能确认模型族与档位时分开选择，否则显示完整 ID。也可选「自定义…」填完整 ID。
- **Codex (`codex`)** 通过 `codex app-server` 逐句流式翻译。点 ↻ 读取可用模型，选择模型后可选 CLI 列出的档位。留空时由 Codex 决定。
- **Claude Code (`claude`)** 通过 `claude -p` 的 `stream-json` 双向流逐句翻译，禁用内置工具、MCP 和会话落盘。选「自定义…」可填别名或完整模型 ID，档位可选填，Picnic 无法预先核对。

三种内置服务初始都跟随账号。切回「账号默认」会同时清除指定的模型和档位。

读到的模型列表保存在 `~/Library/Caches/Picnic/Models/`，下次打开设置可直接选用。它只供挑选，再点 ↻ 才按账号当前提供的模型核对。

内置服务留空路径时会自动查找常见安装目录，只接受白名单内的额外参数。所有路径均可填写绝对路径或以 `~/` 开头的路径。
自定义命令的参数用空格分隔，Picnic 直接启动所选程序，不解析引号或 shell 语法。程序可访问本机文件和网络，请核对命令预览，不要在参数里填写密钥。

## 验证

```sh
swift test                                   # 默认离线，不开相机
PICNIC_RENDER=1 swift test --filter exampleWindow # 离屏渲染到 .build/，含 ReadAloud.png、SpeechSettings.png 和 VoicevoxSetup.png
```

如需验证真实送译，`PICNIC_TEST_SAMPLE=1 swift test --filter liveSample` 会调用 agy 一次，只发送自制样图和指令，可能消耗额度。

## 许可协议

Picnic 采用 [MIT License](LICENSE-MIT) 或 [Apache License 2.0](LICENSE-APACHE) 双重许可，你可以任选其一使用。

可选的本机语音引擎 VOICEVOX 由官方发行包按需下载，使用须遵守 [VOICEVOX 使用条款](https://voicevox.hiroshiba.jp/term/)。

[产品设计](DESIGN.md) · [实现说明](IMPLEMENTATION.md) · [验收清单](TODO.md) · [安全策略](SECURITY.md)
