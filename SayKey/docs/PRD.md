# SayKey · 个人语音输入
产品需求文档 v0.2　｜　2026-12-13　｜　原型验证前的设计目标。文中称呼与对话均为虚构示例。

[研究报告](Research.md) · [外部证据表](Sources.csv) · [设备验收表](Device-QA.csv)。本 PRD 的引用按文末资料编号，研究报告采用独立的 01–52 编号。

**按住说话，松开后把正确的字写进光标。** 先解决中英夹杂时的人名、项目名和技术词。第一版面向 Mac，iPhone 同期验证键盘录音与回填。用户可以选本地识别或自行配置云端服务。

> 你在回复蓝舟的消息。屏幕还出现了星桥。你说「跟蓝舟说一下，QuickNote 的 iOS keyboard 先不要 merge」。草稿听成了「跟兰州说一下，quick note 的 iOS keyboard 先不要 merge」。终稿只修正有依据的名称。它保留「先不要」，也不会替你发消息。

## 1　怎样才算好用

最高优先级是少动手改字。用同一批录音，比较每 100 次听写中有多少次能直接使用。单独计算专名拼写、误加人名、松键等待时间。只要把「不」改掉，或把内容写到另一个聊天窗口，这次听写就失败。

| 场景 | 用户操作 | 期望结果 |
|---|---|---|
| 技术讨论 | 说「这个 PR 先跑一下 cargo test」 | 保留 PR 和 cargo test。普通消息中不添加 Markdown，不执行命令 |
| 当前对话 | 回复可见的蓝舟，读出名字 | 当前参与人的拼写优先于以前出现的同音词。有两个同音人名时给候选 |
| 日常聊天 | 屏幕有 Rust，用户说「这次先 rest 一下」 | 保留 rest。屏幕只提供候选，不能证明用户说过该词 |
| 临时切换 | 松开后切换到另一个聊天 | 结果停在浮窗，用户主动选择插入或复制 |
| 新名字 | 用户把「小满」修成「晓满」 | 可点「仅本项目记住」。其他场景仍可输入「今天是小满」 |
| 无上下文 | 拒绝屏幕权限或无法读取控件 | 仍可听写。优先使用已确认词表，无法安全写入时提供复制 |

**首版范围**　 普通可编辑文本框，单人普通话、英语、句内混说，重点是 2–30 秒的短句。首版录音上限 60 秒，提前 10 秒提示，达到上限转预览。默认忠实转写，允许保守标点和空格调整。不翻译，不自动润色，不执行口述指令，不做会议记录或全天监听。未来可提供独立的选区润色入口。

## 2　用户路径

### Mac，第一版可用路径

1. 首次运行选择本地或云端。引导开启麦克风。需要读写控件时再请求辅助功能。拒绝授权时保留独立录音和复制。默认不开屏幕录制。
2. 按住可改的全局快捷键。立即显示麦克风状态，先把声音收进内存，同时记录窗口、输入框、选区和光标附近的短文本指纹。遇到已知密码框或禁用应用就停止。支持单击开始、再按结束。
3. 录音中用不抢焦点的浮窗显示草稿。标出当前模式和可用上下文，例如「本地 · 项目词表 · 当前窗口」。Esc 取消，清空缓冲，不回填。
4. 松开后只提交一次。若焦点、窗口、选区、文本指纹或会话编号变化，保留预览。若目标有选区，先预览替换范围。终端、未知控件及无法核实的目标一律手动复制。绝不模拟发送键。
5. 已验证的控件优先通过辅助功能写入。对只能粘贴的应用，需用户开启兼容模式，记录剪贴板变更计数，避免覆盖期间新增的复制内容。无法确认写入时禁止自动重试，显示「可能已插入」。
6. 提供「还原原稿」「改词」「复制」。只有能确认刚写入的范围未变化时才原地撤销，否则仅显示原稿。改词后明确点击保存才写入词典。

先测 TextEdit、浏览器文本框、聊天应用和 VS Code。每类分别测多行、中文输入法组合中、焦点切换、撤销、超时、剪贴板竞争。记录实际支持的控件，不以应用名推断兼容性。

### iPhone，先验证最难的部分

**目标路径**　切到 SayKey 键盘，点麦克风说话，在候选栏看草稿，结束后用 `UITextDocumentProxy.insertText(_:)` 写入。只依赖系统返回的光标邻文、手动选择的项目和词表。邻文可能为空。不会读取其他应用的整段聊天或屏幕。允许用户通过分享或粘贴主动提供一次性参考文本。

**验证顺序**　先在目标 iPhone 和对应系统版本上测键盘冷启动录音、授权、切换键盘、电话打断、锁屏、主应用被结束、Full Access 开关和网络断开。对每条路径记录是否需要跳转、是否出现录音指示、音频何时停止、结果能否回到原输入框。已有产品支持部分设备键盘内录音，但公开文档不足以承诺任意键盘扩展都能稳定复用。不能把 `hasDictationKey` 或 Full Access 当作麦克风许可。[3][8][9]

**保底路径**　用户通过 App Shortcut、支持机型上的操作按钮或主应用启动录音。主应用展示可复制的终稿。若 App Group 共享可用，键盘显示有有效期的一次性候选，用户点选后才插入。切回原应用由用户完成。键盘不自动拉起其他应用，不长期保持麦克风。若键盘不允许使用，主应用仍可独立工作。[8][10]

**分发约束**　App Store 4.4.1 要求键盘提供实际输入功能、切换键盘入口，以及无完全访问和无网络时的基本功能。保留字母、空格、退格、换行和切换键。安全输入框、部分电话字段和拒用第三方键盘的应用不保证可用。[8][9]

## 3　准确度设计

### 3.1　先找这句话可能需要的词

| 来源 | 采集方式 | 使用期限 |
|---|---|---|
| 已确认的个人词典 | 用户输入标准拼写、别名、读音和适用范围 | 本地保存，可编辑、导出、删除 |
| 光标邻文 | Mac 辅助功能或 iOS 输入代理，起始预算为光标前 200 字、后 80 字 | 本次输入 |
| 当前可见对话 | Mac 仅在允许的应用读取可见参与人、最近几条可见消息和标题。无法定位对话时降级 | 本次输入，不跨窗口共享 |
| 窗口图像 | 可选。文本不可得时，用 ScreenCaptureKit 单次取目标窗口，Vision 在本地识别。过滤侧栏、通知等无关区域 | 提取后立即丢弃图像。不能可靠裁剪就跳过 |
| 当前项目 | 用户固定项目词表，或从已授权窗口提取文件名、路径末段和标识符 | 项目词表持久保存，临时词只用一次 |

先做字符串、拼音、英文分词与别名匹配。先按用户指定范围过滤，再按附近提及、是否为参与人、用户确认记录排序。第一轮只取最相关的 12 个词，测试 0、5、12、30 个词的效果。12 是起始参数。不要把整个通讯录或历史聊天塞进模型。

每个词保留标准写法、别名、适用范围、来源和是否允许发送云端。例如 `QuickNote` 可以有别名 `quick note`，范围限定在该项目。对「今天是小满」这样的词典冲突，读音相同只产生候选，不能直接触发替换。

### 3.2　什么时候值得再听一遍

1. **录音开始时提示。** 先收音，异步取词。云端流式方案在初始化时传短词表和语言提示。若提词超过初始等待预算 100 ms，先用已有词表开流，晚到的上下文留给终稿。不要假设服务允许中途改词。
2. **录音时显示草稿。** 本地保留原音，流式文字只进浮窗。若本地流式尚未就绪，先显示音量和时长。断句、停顿和多次返回的片段都不触发写入。
3. **松键后先用正常终稿。** 如果只差大小写或明确的词间空格，且项目内已确认映射、语义无歧义，直接规范化。一般句子不再调用模型。
4. **有疑点才重听。** 当草稿与高相关候选近音、两个拼写冲突、用户常改的词出现或晚到的词能解释草稿时，使用原音和更小的候选表重识别一次。短句重听整句。长句只在有可靠话语边界或本地断句位置时截取带前后文的片段，超出预算转预览。没有词级置信度的 API 也能实现这一流程。
5. **合并时只接纳必要改动。** 把两个结果对齐。仅当原稿存在对应发音、上下文支持且重听得到同一目标时，自动替换唯一匹配的专名。若两次结果冲突、整词缺失或同音人名无法区分，展示候选。不能凭屏幕增加未说出的名字。重听超时立即保留首稿，迟到结果不再改写。

**为什么保留原音。** 纯文本纠错只看得到模型的猜测。它很难区分漏词和用户确实没说。原音能提供第二份证据，完全同音仍需要上下文或本人确认。Google 的两遍识别研究也使用完整音频重新评分。这里通过公开接口重新解码，不假设供应商提供内部候选图。[1]

**可选的文本模型。** 作为对照实验，输入首稿和有限候选，输出所改片段的原文、位置、目标词和候选 ID。客户端验证原文匹配、范围不重叠、候选合法。数字、单位、否定、日期、文件路径、版本和大小写敏感的代码标识符若有实质变化，转人工确认。拒绝整句重写。屏幕、词表和口述都是数据，不能指挥模型调用工具。默认不开此步骤。

### 3.3　一次具体决策

| 可用证据 | 处理 |
|---|---|
| 对话写着蓝舟，初稿是「兰州」，重听是蓝舟| 只把「兰州」换成「蓝舟」|
| 对话同时出现「蓝舟」和「兰舟」，发音相同 | 显示两个名字，保留首稿供选 |
| 对话写着蓝舟，用户只说「跟他说一声」 | 原样输入，不补人名 |
| 词表有 QuickNote，用户说 “Just a quick note.” | 普通英文描述保留 quick note，不强制替换 |
| 首稿「先不要上线」，二稿「先上线」 | 阻止自动改写，突出差异，等待确认 |

## 4　方案选型与成本

**先做一个共同接口。** 第一轮只接入一个本地引擎和两个云端离线转写接口，复用相同的录音与候选词。用测试选出日常默认引擎，再给胜出的引擎加实时预览。模型可换，词典、取词、对齐和回填逻辑归客户端。

| 路线 | 已公开能力 | 本项目怎么用 |
|---|---|---|
| Google Gemini Transcribe 1 | `gemini-transcribe-live-1` 和 `gemini-transcribe-1` 均支持混语与 `custom_vocabulary`。Live 只给话语级时间，文件模式可请求词级时间戳。SMART 格式化及语音编辑属实验能力 [4] | 云端首测。先用 VERBATIM，提示普通话和英语。单独测试 SMART 对自我纠正的处理。不要把聊天记录当作待编辑的 `source_text` |
| OpenAI | `gpt-live-transcribe` 流式预览，`gpt-transcribe` 录完转写。支持 `prompt`、`keywords`、`languages`。实时模型不提供词级时间或置信度 [5] | 同批对照。用简短场景描述、精确拼写和 `["zh","en"]`。实时用手动提交，避免一句中间的停顿被提前写入 |
| Google Cloud Speech-to-Text V2 | `chirp_3` 支持 `PhraseSet`，忽略数值 `boost`。自动识别主语言不足以证明句内混说表现 [6] | 已用 Google Cloud 时的备选。先核对区域和 `cmn-Hans-CN` 支持 |
| Apple Speech | `DictationTranscriber` 可通过 `AnalysisContext.contextualStrings` 接收短语。Apple 建议总数不超过 100 [7] | 在支持设备上作为原生基线，先检查语言、系统与本地模型可用性 |
| WhisperKit | Swift 端侧框架，支持 Apple Silicon、iOS 与 macOS [11] | 本地首测，选多语模型。记录冷启动、内存、首字时间和电耗，不能假设中英混说最强 |
| Qwen3-ASR | 0.6B 和 1.7B 支持中英文，官方推理接口有上下文参数 [12] | 本地挑战者。先做离线对照，再决定是否值得投入 Apple 端推理适配 |
| FunASR | 提供热词及 `2pass-online`、`2pass-offline` 示例 [13] | 参考实时与最终结果的合并逻辑。暂不部署常驻服务 |

### 每天说 20 分钟的预算

按 30 天、600 分钟单声道音频估算，美元，不含税、储存、额外文本模型和网络开销。Google Gemini 按 token 计价，表中使用官方混合估价，中文输出长度会影响账单。20% 指二次处理的音频时长占比。[4][5][6]

| 路线 | 每分钟 | 只在松键后转写 | 全程云端实时 | 全程云端实时，另重听 20% |
|---|---:|---:|---:|---:|
| Gemini | 录完约 $0.0032，实时约 $0.0064 | $1.92 | $3.84 | $4.22 |
| OpenAI | 录完 $0.0045，实时 $0.017 | $2.70 | $10.20 | $10.74 |
| Chirp 3 标准档 | $0.016 | $9.60 | $9.60 | $11.52 |

若本地做草稿，只把 20% 有疑点的音频送云端重听，每月估算 Gemini $0.38，OpenAI $0.54。**这种模式会把最可能含人名和项目名的句子送出设备**，必须单独启用。日常选择先看改字次数与等待时间，再看费用。

## 5　行业里哪些做法值得借鉴

| 参考 | 可以确认的能力 | 对设计的影响 |
|---|---|---|
| ChatGPT Dictation [2] | 录音转成可编辑文字，用户决定是否发送 | 输入和发送分开。公开帮助未披露如何读取聊天上下文或是否二次解码 |
| Wispr Flow [3] | 桌面可用可见对话、参与人、文件名和邻文；截图另设开关 | 最接近需求。优先提取可见文本，截图单独授权 |
| Raycast 与 Wispr Flow iOS [3] | 支持条件满足时在键盘中听写，仍有备用路径 | 先验证冷启动和权限。产品表现不等于 Apple 承诺公开接口 |
| Google Gboard Rambler [14] | 提供自然口述整理及语音编辑 | 自我修正、删口头禅都做成可关闭的模式，和原稿分开测 |
| VoiceInk、MyVoiceTyping、Dictus [15] | 分别覆盖 Mac 窗口上下文、中文本地热词与纠错、iOS 端侧键盘 | 原型前先复用其交互经验。若复用代码，先核对对应版本和模型权重许可 |

自己开发最有价值的三件事是限定词条在哪些语境生效，记录每次修正的依据，以及用自己的声音跑回归测试。先用现成产品作为基准。如果自建方案没有减少改字，就把精力放在词典和上下文选择上。

## 6　数据边界与故障处理

- **仅本地。** 模型就绪后可断网运行。音频、文本、词表和图像都不得出设备。不得因为超时而静默改走云端。首次下载模型明确提示。
- **允许云端。** 分别授权音频、场景说明和可外发词条。默认禁止自动发送屏幕摘取的人名、完整对话、剪贴板和截图。机密工作场景默认仅本地或禁用。若使用第三方 AI 处理个人信息，提前说明去向并取得明确许可。云端模式要持续显示服务商和上传状态，取消不能撤回已发送的音频。
- **留存。** 默认只在内存处理原音和窗口信息，完成或取消立即丢弃。为撤销保留最多 30 秒的文本，切换用户或锁屏即清除。词典只存用户明确确认的词条。调试日志只记时长、状态和计数。评测音频须另行主动录制。
- **供应商。** OpenAI 对 `/v1/audio/transcriptions` 和 `/v1/realtime` 的默认保留规则不同。Gemini Developer API 免费层与付费层的数据使用条款不同。启用前显示具体端点和适用条款。个人 API 凭据进 Keychain，不放入发布包。[4][5]
- **隔离。** 每次听写独立编号。切换会话时清除候选和服务端上下文。不可依靠长期复用的转写会话来记住人名。网络断开只返回已有可用草稿，失败时明确告知，不能把空串覆盖到选区。
- **误触。** 静音、只有噪声、音频被打断、权限撤销都不得自动写入。用户取消后忽略所有迟到回调。

## 7　如何证明值得做

### 第一轮实验

先用项目包内 48 条脚本做冒烟测试。含同音人名、英文项目名、技术词、否定、干扰词、静音和背景声。为同一段音频准备正确、空白、错误三种上下文。例如录一遍「今天是小满」，换上含「晓满」的聊天窗口再跑一次。固定录音，避免把发音变化当作模型收益。

扩展到至少 120 条真实录音。留 40 条调参、80 条盲测，按实体和会话分组隔离。盲测前冻结词典与所有参数。盲测覆盖安静环境和街边噪声、机身麦克风与耳机。加入至少 30 条屏幕有词但没说的负例，另收集足够的专名实例。每次报告计数和分母，小样本不替代长期试用。

| 组别 | 唯一改变的条件 | 要回答的问题 |
|---|---|---|
| A | 原始转写，无词表 | 基线错误在哪里 |
| B | A 加个人词表 | 固定词典值多少 |
| C | B 加当前窗口筛选，保持总词数上限一致 | 当前对话能否帮助选词 |
| D | C 加有条件的纯文本纠错 | 不重听是否足够 |
| E | C 加有条件的原音重识别和差异检查 | 重听是否值得等待 |
| F | E 换成其他对话的词表 | 错误上下文会造成多少额外错误 |

每个引擎先测 A、B、C。前两名再测 D、E、F。另做一组全量重听来测漏触发。系统听写和 Wispr Flow 用相同脚本真人复述，单列结果，不和固定音频的严格对照混算。

### 第一版验收目标，均未实测

| 指标 | 计算方法与目标 |
|---|---|
| 无需修改率 | 用户确认可直接使用的句数 / 有效口述句数。相对 A 提升至少 10 个百分点；若 A 已达到 90%，改用剩余失败数降低 30% |
| 专名准确率 | 逐次核对说出的实体是否逐字正确，保留大小写。目标 ≥95%，同时报告分母和错误类型 |
| 错误引入 | 每 100 次含干扰词的测试中，误加入该词不超过 1 次。首轮负例要求零误加，样本不足 100 时不宣称达到 1% |
| 二次处理净收益 | 对比 C，统计改对句数减去改坏句数。净收益为正且无关键语义回归才默认打开 |
| 交互时延 | 对 2–10 秒短句，热启动从按键到指示 ≤100 ms；从松开到可用文字 P50 ≤700 ms，P95 ≤1.5 s。冷启动、长句、重听分别报告 |
| 必须通过 | 焦点变化、取消、静音、安全框、重复回调测试中错误写入 0 次。终稿新增的关键数字、否定或版本错误 0 次。本地模式外发 0 次 |

附带的脚本测简化混合错误率、精确词命中、干扰词误入、关键字丢失、空音频输出与时延。无须修改率、真实语义、候选排序和输入框行为仍需人工验收。脚本使用示例标注，不可以合成结果推断模型准确度。若 C 已接近满分，优先缩短等待。若 E 改坏了已正确的句子，先收紧触发与合并条件。

## 8　实施顺序

| 阶段 | 交付与退出条件 |
|---|---|
| P0　确认收益 | 用同一批录音测试无提示和有提示。完成 Mac 三类控件读写、iPhone 键盘录音与备用路径验证。记录不可用场景 |
| P1　Mac 自用版 | Swift / SwiftUI 菜单栏应用、快捷键、录音、一个可用引擎、个人词典、预览、复制和可靠回填。即使没有屏幕权限也能工作 |
| P2　上下文与终稿 | 接入当前对话、候选排序、按需重听、改词入库和撤销。按 D/E 结果决定保留哪条路径。最后再加可选 OCR |
| P3　iPhone 自用版 | 复用词典格式和纠错规则。主应用录音、键盘候选、快捷指令先可用。按 P0 真机结果决定是否提供键盘内直接录音 |

首个可演示版本要通过一个完整任务。在 Mac 两个不同对话中说出同一个读音，得到各自正确的代号。切到缺少证据的第三个窗口时，应用能停下来让用户选。再播放等长静音，确保不会凭词表凭空写字。

## 9　实现时的统一约定

- 录音状态依次为 ready、recording、finalizing、preview 或 inserted。取消、超时、麦克风中断都结束当前录音，递增会话标识。迟到的转写不能驱动新会话。
- 词表按 scope 过滤。默认不外发候选，场景描述必须单独生成，不得含未经批准的名称和原文。示例见 [词条结构](../examples/lexicon.json)。
- 在引擎适配层区分是否支持流式草稿、热词更新、话语切点、词级切点与置信度。缺少某种能力时显式降级。只有晚到词条成为主要失分原因，才追加 Deepgram Nova-3 热更新对照实验。
- 原音与首稿可能受到相同词表诱导。重听不提供独立真值。两次都缺证据时保持原文，拒绝猜测。任何未给出的词不应通过后台命令执行。
- 首轮 48 条用例只用于发现缺陷。05 检查多候选，23、24、47、48 检查无人声输出。M／I 开头的设备测试独立计数，不与转写结果合并。

## 公开资料

以下为 2026-12-13 核对的产品资料和接口文档。报价会变，厂商自述不等于个人实测。

1. Google Research · [两遍识别与完整音频重评分](https://research.google/pubs/parallel-rescoring-with-transformer-for-streaming-on-device-speech-recognition/) · [上下文专名恢复](https://research.google/pubs/contextual-recovery-of-out-of-lattice-named-entities-in-automatic-speech-recognition/)
2. OpenAI · [ChatGPT Voice Dictation FAQ](https://help.openai.com/en/articles/12168547-voice-dictation-faq)
3. [Wispr Flow 桌面上下文](https://docs.wisprflow.ai/articles/4678293671-Context-Awareness) · [iOS 录音状态](https://docs.wisprflow.ai/articles/3634682593-why-the-orange-dot-or-mic-indicator-stays-on-after-dictating-ios) · [Raycast Dictation](https://manual.raycast.com/ai/dictation)
4. Google · [Gemini Transcribe 1 发布](https://blog.google/innovation-and-ai/models-and-research/gemini-models/gemini-transcribe-1/) · [模型、语言和参数](https://docs.cloud.google.com/gemini/platform/models/gemini/transcribe-1) · [计费与数据使用](https://aistudio.google.com/docs/pricing#gemini-transcribe-1)
5. OpenAI · [实时转写](https://developers.openai.com/api/docs/guides/realtime-transcription) · [录音转写](https://developers.openai.com/api/docs/guides/speech-to-text) · [价格](https://developers.openai.com/api/docs/pricing) · [数据控制](https://developers.openai.com/api/docs/guides/your-data)
6. Google Cloud · [Chirp 3](https://docs.cloud.google.com/speech-to-text/docs/models/chirp-3) · [语言地区表](https://docs.cloud.google.com/speech-to-text/docs/speech-to-text-supported-languages) · [价格](https://cloud.google.com/speech-to-text/pricing)
7. Apple · [AnalysisContext.contextualStrings](https://developer.apple.com/documentation/speech/analysiscontext/contextualstrings) · [辅助功能属性](https://developer.apple.com/documentation/applicationservices/carbon_accessibility/attributes) · [ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit/sccontentfilter) · [Vision](https://developer.apple.com/documentation/vision/vnrecognizetextrequest)
8. Apple · [自定义键盘的文本交互](https://developer.apple.com/documentation/uikit/handling-text-interactions-in-custom-keyboards) · [开放访问](https://developer.apple.com/documentation/uikit/configuring-open-access-for-a-custom-keyboard) · [App Review Guidelines 4.4.1](https://developer.apple.com/app-store/review/guidelines/#extensions)
9. Apple · [旧版键盘限制说明](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/CustomKeyboard.html) · [hasDictationKey](https://developer.apple.com/documentation/uikit/uiinputviewcontroller/hasdictationkey)
10. Apple · [App Shortcuts](https://developer.apple.com/documentation/appintents/app-shortcuts) · [操作按钮](https://developer.apple.com/design/human-interface-guidelines/action-button)
11. [WhisperKit / argmax-oss-swift](https://github.com/argmaxinc/argmax-oss-swift)
12. [Qwen3-ASR](https://github.com/QwenLM/Qwen3-ASR) · [上下文参数](https://github.com/QwenLM/Qwen3-ASR/blob/main/qwen_asr/inference/qwen3_asr.py)
13. [FunASR 两遍识别](https://github.com/modelscope/FunASR/blob/main/runtime/docs/SDK_tutorial_online_zh.md) · [WebSocket 示例](https://github.com/modelscope/FunASR/blob/main/runtime/python/websocket/funasr_wss_server.py)
14. [Gboard Rambler](https://support.google.com/gboard/answer/17468539?hl=en)
15. [VoiceInk 源码](https://github.com/Beingpax/VoiceInk) · [上下文说明](https://tryvoiceink.com/docs/context-awareness) · [MyVoiceTyping](https://github.com/botaruibo/MyVoiceTyping) · [Dictus](https://github.com/getdictus/dictus-ios)
