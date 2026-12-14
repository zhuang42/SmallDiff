# SayKey · 中英语音输入研究报告

2026-12-13　｜　v0.2　｜　[全部来源](Sources.csv)

## 先把名字写对，再决定是否重听

SayKey 要解决的具体问题是，用户在不同对话里说同一句中英混合的话，能否一次得到可直接使用的文字。最先验证的是上下文带来的净收益。

> **建议立项。** Mac 先做按键录音、光标附近取词和安全回填。iPhone 同期验证键盘内冷启动录音。先做录完转写的准确度对照，再给胜出的方案加实时草稿。

### 一段录音，三个结果

假设说话人读出「lán zhōu，文档发你了」。把同一段录音分别放进三个窗口，其他设置保持一致。以下是产品期望，尚未经过语音模型实测。

| 窗口线索 | 应当出现的文字或操作 |
|---|---|
| 当前对话只有代号「蓝舟」 | 蓝舟，文档发你了。 |
| 当前对话只有代号「兰舟」 | 兰舟，文档发你了。 |
| 两个代号同时出现 | 显示两个候选，等用户选择。 |
| 只说「文档发你了」 | 无论窗口出现谁，都不补称呼。 |

### 最影响选型的三个事实

**平台。** Mac 能按权限读取控件和窗口。iPhone 键盘拿到的是输入代理，不能预设它能读取聊天记录。 [〔16〕](https://developer.apple.com/documentation/uikit/handling-text-interactions-in-custom-keyboards)[〔19〕](https://developer.apple.com/documentation/applicationservices/carbon_accessibility/attributes)[〔20〕](https://developer.apple.com/documentation/screencapturekit/sccontentfilter)

**识别。** 热词可以提高生僻词命中，也可能把普通词改坏。常见词、同音词和无关窗口都要纳入回归集。 [〔01〕](https://www.isca-archive.org/interspeech_2026/he26c_interspeech.html)[〔03〕](https://www.isca-archive.org/interspeech_2023/harding23_interspeech.html)

**成本。** 每月说 600 分钟时，两个主测云端方案的录后转写月费估算相差 0.78 美元。先比改字次数和等待时间。 [〔26〕](https://aistudio.google.com/docs/pricing#gemini-transcribe-1)[〔30〕](https://developers.openai.com/api/docs/models/gpt-transcribe)

### 证据口径

调研截至 2026-12-13。接口能力以当前文档为准，产品体验采用厂商说明，算法依据优先用同行评审研究。开源演示只证明有人展示过某条路径。文中编号可点击，完整来源见 Sources.csv。未调用收费接口或在目标设备跑分。

---

## 第二遍识别什么时候有用

「再跑一遍」有三种不同做法。能否看到原音、其他候选和当时的上下文，决定了第二遍可以纠正哪些错误。

| 方法 | 输入和优势 | 主要风险 |
|---|---|---|
| 受限文本纠错 | 首稿和白名单。适合 QuickNote 的大小写和空格 | 漏词缺少声学证据，容易根据窗口补写 |
| 原音重新解码 | 同一段音频加精简词表。可在停止录音后利用晚到的上下文 | 多一次等待和计算。两次识别可能受同样的提示误导 |
| 候选重评分 | 利用多候选和完整音频调整顺序，研究系统已有验证 [〔04〕](https://research.google/pubs/parallel-rescoring-with-transformer-for-streaming-on-device-speech-recognition/) | 商业 API 可能没有暴露解码器候选，无法直接照搬 |

### 中英混说有何研究依据

**热词有价值。** Interspeech 2026 的 LLM-HB 在 ASRU2019 测试集、15 个干扰词设置下报告 5.85% 混合错误率，相对其基线降低 20.30%。研究同时改变了模型结构和训练方式，不能把全部收益归因于词表。 [〔01〕](https://www.isca-archive.org/interspeech_2026/he26c_interspeech.html)

**保留声音有依据。** Interspeech 2021 的中英混说实验把声学特征用于拼写纠错，相对其基线降低 11.14% 错误率。它支持保留声学证据的方向，不能预测重复调用云 API 的收益。 [〔02〕](https://www.isca-archive.org/interspeech_2021/zhang21d_interspeech.html)

**误改也要计数。** Interspeech 2023 指出过强的偏置会伤害日常词。因此每轮同时看「原本错、后来对」和「原本对、后来错」。不同研究的相对改善不能相加。 [〔03〕](https://www.isca-archive.org/interspeech_2023/harding23_interspeech.html)

> **决策规则**　首稿含可疑近音词时才重听。读音一样且有多个同样合理的候选，就直接让用户选。二次解码的目标是减少人工修改，重听次数本身没有价值。

落地时先做词典范围过滤，再试拼音或英文近音召回。对照普通字符串检索，核对是否真正找回漏掉的专名。语音相似度作为检索信号有公开研究可参考。 [〔05〕](https://arxiv.org/abs/2409.15353)

---

## 从现有产品中拆出可复用的设计

桌面端可以分开控制「读到多少」与「发出去多少」。手机端的首要问题是能否在用户想输入的地方顺畅开始和结束录音。

| 产品 | 公开资料能确认什么 | SayKey 的决定 |
|---|---|---|
| Wispr Flow [〔08〕](https://docs.wisprflow.ai/articles/4678293671-Context-Awareness) | 桌面可利用可见对话、参与人和文件名。截图有单独开关 | 先用当前输入框，扩展到可见对话需要再授权 |
| Aqua Voice [〔09〕](https://aquavoice.com/guide/deep-context) | Deep Context 默认关闭，屏幕权限和留存配置相互独立 | 采集、云端使用、保存设置分别控制 |
| ChatGPT [〔10〕](https://help.openai.com/en/articles/12168547-voice-dictation-faq) | 听写后可在发送前编辑，内部重听和上下文机制未披露 | 输入后不替用户发送，不假设 API 自动拥有聊天历史 |
| Gboard Rambler [〔11〕](https://support.google.com/gboard/answer/17468539?hl=en) | 提供口语整理、重写与语音编辑 | 忠实转写作为默认，整理和编辑单独测 |
| Raycast、Flow [〔12〕](https://manual.raycast.com/ai/dictation)[〔13〕](https://docs.wisprflow.ai/articles/3634682593-why-the-orange-dot-or-mic-indicator-stays-on-after-dictating-ios) | 满足条件时可在键盘内录音。环境不支持时存在备用路径 | 先测冷启动和录音结束，不能只测主应用刚打开的路径 |
| VoiceInk [〔44〕](https://tryvoiceink.com/docs/context-awareness) | 可把选区、剪贴板或屏幕文字送入增强流程 | 首版关闭剪贴板读取，单独衡量识别前提示的作用 |

### 自己做的理由

现有产品已经覆盖按键听写和屏幕上下文。一个个人项目仍有三处值得投入。

**一条规则只对一个项目生效。** 在项目里把 quick note 写成 QuickNote。普通英文 “Just a quick note” 保留日常写法。

**用户知道词从哪里来。** 调试时展示候选的来源类别和替换理由。如需修正，只在用户确认后写入词典。自动观察全部编辑可能把一次性改写学成永久习惯。 [〔47〕](https://github.com/botaruibo/MyVoiceTyping)[〔48〕](https://github.com/platx-ai/Talk)

**更换模型时能回归。** 若真实试用中现成工具与自建版本改字次数相同，就缩小开发范围，优先保留本地词典、隐私策略与评测集。

---

## 云端接口怎么选

第一批比较 Gemini 与 OpenAI 的录后转写。给两者相同的音频和允许外发的候选词，分别测空词表与敏感词过滤后的短词表。随后再比较实时模式。

| 接口 | 能力边界 | 接入建议 |
|---|---|---|
| Gemini Transcribe 1 [〔24〕](https://docs.cloud.google.com/gemini/platform/models/gemini/transcribe-1)[〔25〕](https://blog.google/innovation-and-ai/models-and-research/gemini-models/gemini-transcribe-1/) | 2026-12-10 发布。两种接口均支持混语和最多 1,000 条词汇。实时给话语时间，文件模式可选词级时间 | 从 VERBATIM 开始。SMART 为实验能力，实时下需要手动断句，且与词级时间不兼容 |
| OpenAI [〔28〕](https://developers.openai.com/api/docs/guides/realtime-transcription)[〔29〕](https://developers.openai.com/api/docs/guides/speech-to-text)[〔50〕](https://developers.openai.com/api/docs/guides/transcription) | gpt-live-transcribe 返回增量和终稿，不提供词级时间或置信度。gpt-transcribe 可做录后识别 | 传 prompt、keywords 和 languages。不要依赖低置信度阈值作为唯一重听条件 |
| Deepgram Nova-3 [〔35〕](https://developers.deepgram.com/docs/keyterm)[〔36〕](https://developers.deepgram.com/docs/nova-3-language-prompting) | 多语模式支持普通话及语言提示。流式可更新热词，更新会替换整张表 | 若窗口取词经常晚于开口，优先追加此对照。新热词不可假定能回改已定稿文字 |
| Soniox [〔37〕](https://docs.soniox.com/stt/concepts/context) | 把场景、上下文文本和术语分开输入 | 借鉴其字段设计。默认仅发送经过批准的词条 |
| Google Chirp 3 [〔33〕](https://docs.cloud.google.com/speech-to-text/docs/models/chirp-3)[〔52〕](https://docs.cloud.google.com/speech-to-text/docs/speech-to-text-supported-languages) | PhraseSet 支持术语提示，忽略数值 boost。语言适配与区域有关 | 已有 Cloud STT 基础设施时考虑。不要把自动选择主语言视为句内混语保证 |

### 两个容易遗漏的实现细节

**切换窗口时清理会话。** OpenAI 明确说明 gpt-transcribe 在实时会话中会使用此前转写轮次。跨对话复用这类会话会带入旧信息。每次按键使用独立上下文，长句才在本次录音内部续接。 [〔28〕](https://developers.openai.com/api/docs/guides/realtime-transcription)

**先保存开头的音频。** 如果取词和连接仍在准备，先把开头音频暂存在内存。模型不支持热更新时，迟到的词只给第二遍使用。建议预算为 100 ms，需在目标设备验证。

> **修正旧版假设**　不能从 Gemini Live 或 OpenAI 实时稿直接得到逐词切点。短句整段重听，长句用可靠的话语边界或本地断句。没有可信边界时显示候选。 [〔24〕](https://docs.cloud.google.com/gemini/platform/models/gemini/transcribe-1)[〔28〕](https://developers.openai.com/api/docs/guides/realtime-transcription)

---

## Mac 先验证回填，iPhone 先验证录音

### Mac 的最小权限链

1. 麦克风可用时，独立录音和手动复制就能工作。明确拒绝的应用或安全输入框直接停止。
2. 获得辅助功能权限后，读取焦点控件、选区和少量邻文。只在得到授权且能定位当前对话时提取参与人。 [〔19〕](https://developer.apple.com/documentation/applicationservices/carbon_accessibility/attributes)
3. 若控件不提供文本，再让用户单独开启窗口捕获。限定目标窗口，用 Vision 在本地取词。无法排除无关内容就跳过。 [〔20〕](https://developer.apple.com/documentation/screencapturekit/sccontentfilter)[〔21〕](https://developer.apple.com/documentation/vision/vnrecognizetextrequest)
4. 写入前重新检查窗口、输入框、选区、会话和邻文。任何条件变化都转入预览。终端只允许手动复制，不模拟回车。

### iPhone 的证据为什么看似矛盾

| 证据层级 | 查到的事实 | 可以得出的结论 |
|---|---|---|
| Apple 文档 [〔14〕](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/CustomKeyboard.html)[〔15〕](https://developer.apple.com/documentation/uikit/configuring-open-access-for-a-custom-keyboard)[〔16〕](https://developer.apple.com/documentation/uikit/handling-text-interactions-in-custom-keyboards) | 历史文档记载麦克风限制。当前开放访问文档与输入代理文档描述不同权限 | 不承诺原生扩展录音必定可用。邻文可为空 |
| 已发布产品 [〔12〕](https://manual.raycast.com/ai/dictation)[〔13〕](https://docs.wisprflow.ai/articles/3634682593-why-the-orange-dot-or-mic-indicator-stays-on-after-dictating-ios)[〔51〕](https://www.raycast.com/changelog/ios) | 已提供键盘内听写且设有备用路径 | 目标体验有真实先例。未确认其内部做法 |
| 社区演示 [〔18〕](https://github.com/stephancill/ios-keyboard-dictation) | 有通过 WebKit 录音的示例 | 属于可行性线索。系统更新、权限行为与审核仍需验证 |

**第一条路径**　用户在键盘上明确开始录音。只有冷启动、授权撤销、电话打断和收起键盘后停止录音都通过，才考虑默认开放。不得偷偷保留后台录音会话。

**第二条路径**　用户通过 App Shortcut 或主应用录音，主动复制，或切回键盘点选一次性候选。主应用不可用时仍保留基础输入和切换键。 [〔17〕](https://developer.apple.com/app-store/review/guidelines/)[〔49〕](https://developer.apple.com/documentation/appintents/app-shortcuts)

> **发布门槛**　分别核查 App Review 2.5.4、2.5.14、4.4.1 和 5.1.2(i)。明确展示麦克风状态，单独披露第三方 AI 数据去向并取得相应授权。审核通过仍是待验证事项。 [〔17〕](https://developer.apple.com/app-store/review/guidelines/)

---

## 本地引擎和开源代码怎么用

本地方案先争取断网可用，其次才追求流畅的实时草稿。把录音、候选词选择和最终写入留在应用中，引擎只接收必要的音频和词表。

| 候选 | 已核实的能力 | 最先验证什么 |
|---|---|---|
| Apple Speech [〔22〕](https://developer.apple.com/documentation/speech/dictationtranscriber)[〔23〕](https://developer.apple.com/documentation/speech/analysiscontext/contextualstrings) | DictationTranscriber 可在支持的语言上本地工作，支持短词提示。建议总计最多 100 条 | 分别测已安装语言和句内切换。不把单语可用当成双语一定可用 |
| WhisperKit [〔38〕](https://github.com/argmaxinc/argmax-oss-swift) | Argmax 提供 Apple 平台 Swift 框架，项目为 MIT，另有第三方声明 | 多语权重的首字时延、发热、内存、耳机切换和断网表现 |
| Qwen3-ASR [〔39〕](https://github.com/QwenLM/Qwen3-ASR)[〔40〕](https://github.com/QwenLM/Qwen3-ASR/blob/main/qwen_asr/inference/qwen3_asr.py)[〔41〕](https://github.com/ontypehq/mlx-swift-asr) | 官方有 0.6B、1.7B，Python 接口有 context。官方仓库 Apache-2.0，社区 Swift 移植另有许可 | 先测 0.6B，再比较 1.7B。逐一验证移植版是否保留上下文与流式能力 |
| FunASR [〔42〕](https://github.com/modelscope/FunASR/blob/main/runtime/docs/SDK_tutorial_online_zh.md)[〔43〕](https://github.com/modelscope/FunASR) | WebSocket 示例区分两遍输出，有热词配置。代码许可和模型许可分开 | 参考合并方式。若端侧已经够快，首版不必部署独立服务 |

### 整机项目的参考价值

**Mac。** VoiceInk 适合研究窗口、选区和增强模式，仓库包含 GPL 条款。MyVoiceTyping 适合研究中文研发词表。Talk 展示从用户编辑中学习的产品思路。先借鉴交互，复用前核对具体版本和依赖。 [〔44〕](https://tryvoiceink.com/docs/context-awareness)[〔45〕](https://github.com/Beingpax/VoiceInk/blob/main/LICENSE)[〔47〕](https://github.com/botaruibo/MyVoiceTyping)[〔48〕](https://github.com/platx-ai/Talk)

**iPhone。** Dictus 提供本地键盘和 WhisperKit 的实现参考，其仓库标注 MIT。它的目标语言和硬件环境不等于本项目的中英混说场景。 [〔46〕](https://github.com/getdictus/dictus-ios)

> **首轮只深入一个本地实现。** Apple 原生听写作为体验基线。Swift 集成速度优先时先试 WhisperKit。若中文专名持续失分，再用同一组录音挑战 Qwen3-ASR。不要把社区公布的纯模型推理时间当成松键到回填的完整延迟。

本包不含第三方代码、模型或权重。固定具体依赖版本后，应分别检查框架、权重、量化转换产物与分发条款。

---

## 月费与数据边界一起比较

按 30 天、每天 20 分钟单声道录音计算。下表为美元估算。第二遍按录音时长的 20% 计费，不按句数计算。未计税、网络、模型下载与额外文本处理。

| 月度路径 | Gemini [〔26〕](https://aistudio.google.com/docs/pricing#gemini-transcribe-1) | OpenAI [〔30〕](https://developers.openai.com/api/docs/models/gpt-transcribe)[〔31〕](https://developers.openai.com/api/docs/models/gpt-live-transcribe) | Chirp 3 [〔34〕](https://cloud.google.com/speech-to-text/pricing) |
|---|---:|---:|---:|
| 录完转写全部 600 分钟 | $1.92 | $2.70 | $9.60 |
| 全程实时 | $3.84 | $10.20 | $9.60 |
| 全程实时，再重听 120 分钟 | $4.22 | $10.74 | $11.52 |
| 本地首稿，云端只听 120 分钟 | $0.38 | $0.54 | $1.92 |
| 两遍都在本地 | $0 | $0 | $0 |

**复算方法。** 以 Gemini 为例，全程实时加重听使用 600 × 0.0064 + 120 × 0.0032 = 4.224 美元。官方按音频与文本 token 给出混合估算，中文输出密度会影响实际费用。Cloud STT 另有按请求秒数进位等规则。 [〔26〕](https://aistudio.google.com/docs/pricing#gemini-transcribe-1)[〔34〕](https://cloud.google.com/speech-to-text/pricing)

### 便宜的混合方案也可能发出最敏感的片段

人名和内部项目名往往恰好最容易触发重听。因此「只上传五分之一」不代表隐私风险也只剩五分之一。默认本地模式，云端模式明确展示供应商、音频范围及允许外发的词。共享窗口、密码框、机密应用和来源未知时保守降级。

**OpenAI。** 官方表格中，/v1/audio/transcriptions 的默认滥用监测日志与应用状态均为 None，/v1/realtime 的滥用监测日志为 30 天。不能把一条路径的结论套给另一条路径。 [〔32〕](https://developers.openai.com/api/docs/guides/your-data)

**Google。** Gemini Developer API 的付费服务条款要求关联活跃计费账户的项目。条款规定不将付费服务的提示和回答用于改进产品，但有有限期的安全日志。不能把免费层或其他 Google Cloud 产品混为一谈。 [〔27〕](https://aistudio.google.com/docs/terms#paid-services)

> **建议**　工作场景默认仅本地，云端先用虚构词表。日志保留计数、时延与错误类型。清空本地缓冲区不能撤回已发送的数据。

---

## 用同一段录音决定是否上线

通用榜单可能把全部字母转成小写，再归一化标点和数字。对软件输入而言，QuickNote 和 quicknote 的区别可能正是用户需要改的地方。混合错误率只能作为一项指标。 [〔06〕](https://artificialanalysis.ai/methodology/speech-to-text)[〔07〕](https://www.mdpi.com/2076-3417/12/19/9541)

### 配对实验

| 组别 | 只改变一项 | 关注结果 |
|---|---|---|
| A → B | 从无提示改为固定个人词典 | 用户常用词能找回多少 |
| B → C | 保持词数预算，按当前窗口重选 | 上下文额外贡献及误加词 |
| C → D | 对疑点做受限文本纠错 | 单靠首稿能解决多少问题 |
| C → E | 对同样的疑点改用原音重听 | 相比 D，多修对几句、多等多久 |
| E → F | 换成无关窗口，保持其他设置 | 测量带入旧人名和技术词的风险 |

**第一轮。** 使用包内 48 条合成场景脚本。03–05 共用一段发音，05 单独检查是否请求候选。每个引擎先测 A/B/C。记录被修好、被改坏、漏触发与多余重听，再给表现最好的两条路线测 D/E/F。

**第二轮。** 另录至少 120 条真实短句。40 条调参，80 条盲测。按会话、实体与原始录音分组，禁止同源样本跨组。盲测时固定词表和版本。调换展示顺序，隐藏引擎名称，由使用者判定可否不改就用。

**通过条件。** 优先看无需修改率，再看专名、普通词误伤、P95 等待和新增关键错误。若 C 已达标且 E 没有净改善，就保留 C。若 E 增加否定、金额或版本错误，先降为人工选择。错窗、取消后写入、离线外发必须为零。

> **如何解读零错误**　即使 30 个独立负例中零误加，单侧 95% 二项上界仍约为 9.50%。在独立同分布假设下，需要至少 299 个零失败负例才能把上界压到 1% 以下。重复播放同一段录音不增加独立样本数。

交付包中的评分器用合成结果做了功能检查。真实使用的准确度、延迟和平台兼容性仍待设备验证。
