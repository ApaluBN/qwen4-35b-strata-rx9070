# Qwen4-35B-A3B 在 RX 9070 上的 Strata 调优实测

## 2027-01-01 更新 · 专家查看器与显存预留实测

下载 [Strata-Experts.cmd](./Strata-Experts.cmd)，等模型加载完成后双击。工具用 Windows PowerShell 读取最近一次 Strata 启动日志，重新打开即可刷新。绿色表示 GPU 和 RAM 合计覆盖全部 10,240 个专家，黄色显示缺口。最近一次解码的 GPU 命中率单独显示。连续比较专家文件累计读取量，可以检查推理期间是否新增文件读取。

当前配置为 256K 上下文、KV INT8、KV Resident 32768、MTP 3、Prefill Auto、RAM Keep 4 GiB、Resident Headroom 4 GiB、显存预留 **1280 MiB**。下方原文和 CSV 保留早期实验记录。

| 显存预留 | GPU 专家 | RAM 补充 | 144951 tokens | 154551 tokens | 176951 tokens |
|---|---:|---:|---:|---:|---:|
| 512 MiB | 5065 | 5175 | 100.9 | 112.5 | 124.4 |
| 1024 MiB | 4734 | 5506 | 108.4 | 115.3 | 111.5 |
| 1280 MiB | 4678 | 5562 | 110.8 | 120.1 | 109.6 |

各档各测一轮，表中列出共同输入长度的解码速度（tok/s），每次生成 512 tokens。请求顺序和前缀复用存在差异。三档均出现 479.5 MiB 共享显存溢出警告。

早期在 156018 tokens 时从 88.9 降至 38.6 tok/s，同期共享显存增加约 1.5 GiB，具体原因仍待确认。改用 4 GiB 内存余量和 1024 MiB 显存预留后，真实任务达到 207122 tokens，71 条输出至少 100 tokens 的请求综合解码 133.6 tok/s。

1280 MiB 压测时专家覆盖率为 100%，长提示借用槽位有 1535/1535 个 RAM 副本。随后桌面启动时 RAM 预算降至 8.39 GiB，GPU 4564 个、RAM 5403 个，共 9967 个（97.33%），缺 273 个，借用槽位副本 0/1536。每次加载后的实际覆盖率可用查看器核对。

---

**日常配置选用 256K 上下文、512 MiB 显存预留、INT8 KV、Auto Prefill、MTP Spec 3、RAM KEEP 4 GiB 和 Headroom 2.5 GiB。** 在这台 32 GB Windows 主机上，桌面端文件索引器编程题一次生成 4,104 tokens，解码速度 **154.5 tok/s**，请求耗时 **27.20 秒**。清理内存后，按相同参数启动的独立实例测得 **150.3 tok/s**。

长上下文单独测试。Auto Prefill、Headroom 4 GiB 两次从头读取 259,973 tokens，分别耗时 99.67 秒和 105.22 秒，都找回了开头的目标词。**最终 2.5 GiB 日常档尚未做同长度验收**。窗口上限 262,144 包含提示和生成内容，长输入检索只生成了十几个 token。

[查看 177 条脱敏引擎记录](benchmarks.csv) · [测试口径与复现](#测试口径与复现) · [完整专家常驻实验](#完整专家常驻实验)

## 测试环境

| 项目 | 实机配置 |
|---|---|
| CPU | Ryzen 7 9700X，8 核 16 线程 |
| GPU | Radeon RX 9070 **非 XT**，16 GB，gfx1201 |
| 内存 | 2 × 16 GB DDR5-6000，Windows 自动管理页面文件 |
| 平台 | Windows，AMD 驱动 32.0.32031.5009，HIP |
| Strata | Desktop 0.1.98，Q4-lite 引擎 0.1.99 |
| 模型 | qwen4-35b-a3b-gsq-rco-q4_k_s-abliterated，qwen4exp_q4_lite |
| 组件 | trunk40 GSQ-RCO Q4_K_S abliterated，PLE 用 UD-Q6_K_XL 第 2 分片，40×256 专家 profile，mtp-rt-blk40，视觉编码器用 CPU |

## 日常配置和启动核验

以下是本机安装 JSON 的**局部字段**。先退出模型、备份原文件，再按字段合并。模型路径、分片和插件配置沿用自己的安装。已有 user_args 时按参数名更新对应值，避免重复选项。
~~~json
{
  "vram_reserve_mib": 512,
  "qwen4_mtp_spec": 3,
  "ui_resource_profile": "performance",
  "user_args": ["--prefill", "auto", "--kv", "int8", "--vram-reserve-mib", "512"],
  "env": {
    "STRATA_RAM_KEEP_GIB": "4",
    "STRATA_RESIDENT_HEADROOM_GIB": "2.5"
  }
}
~~~

在 Desktop 中开启 MTP，选择 262144 上下文和 HIP。核对启动日志中的有效参数，尤其是桌面端可能覆盖的 Spec 和显存预留。本机旧 args 中存有 Spec 2，桌面端按 qwen4_mtp_spec 生成了 Spec 3。以下只列关键项。

~~~text
--expert-cache auto --max-context 262144 --kv-resident 32768
--prefill auto --kv int8 --vram-reserve-mib 512 --spec 3 --spec-min-p 0.5
~~~

- 本机 Auto 选中 6144 token 分块上限，实际块长取决于输入。PCIe 和 host-core 使用默认策略，最终桌面端这次启动显示 pcie_frac=0.00。
- RAM KEEP 参与完整专家区的分配判断。放不下时，Strata 使用 mmap 和热专家副本，Headroom 控制这一步的预算。2.5 GiB 是预算参数，Windows 的实时可用内存会随负载变化。核对日志中 hottest experts leaves 2.50 GiB free，另一条预算日志会把小数显示成整数。
- 这次桌面端 GPU 放入 5,014 个专家，RAM 补足 5,226 个，合计 10,240 个。长提示临时借用的 1,535 个槽位都有额外 RAM 副本，合计 RAM 专家占用 10.51 GiB。预热后专家文件累计读取计数在整道编程题中保持 1.7 MB。用相邻计数之差衡量每次新增的逻辑读取量。
- 这次加载后剩余 686 MiB 显存，WDDM 报告约 479.5 MiB 共享显存溢出。512 MiB 是请求的预留值。启动时可用显存、专家槽位和 Windows 提交余量都随后台负载变化。

## 调优过程

### 从初始配置到驻留更多专家

最初显存预留 1536 MiB、KV FP16、Prefill 4096。切换到 512 MiB、INT8 和 2048 后，KV 锁定内存从约 5.00 降至 2.58 GiB。随后把 RAM KEEP 从 7 调到 4、Headroom 从 6 调到 2，观察到 RAM 专家缓存从 2.65 增至 6.57 GiB。同一条 Python 教程题首次解码从 41.1 到 50.4 tok/s，重复请求从 58.0 到 66.4 tok/s。早期数据来自当时的测试记录，多项参数和后台负载均有变化。

绑核交叉测试中，first 和 last 各启动两次。last 最快那轮的 RAM 缓存达 8.78 GiB，另三次只有 6.55–6.99 GiB。缓存接近时两个提示词各有胜负，因此沿用默认绑核。

### 内存、PCIe 与 MTP

下表用完整短测的总生成量除以总解码时间。每轮两道题各请求两次，每次 512 tokens。各组只在组内比较，自动分配的专家容量和 PCIe 路由随启动变化。

| 参数 | 各档实测解码速度（tok/s） | 选择依据 |
|---|---|---|
| Headroom（GiB） | 1 → 116.8，1.5 → 98.8，1.75 → 105.3，2 → 120.6 | 1 GiB 两次达到全覆盖，但长输入时物理余量曾低至约 360 MiB。后续单独测更高预留 |
| PCIe 分流 | Auto → 114.2，0.25 → 120.8，0.35 → 105.6，0.45 → 108.5 | 0.25 短测领先，11K 输入平均首响应 13.13 秒，Auto 为 10.42 秒。保留 Auto |
| MTP 深度 | 2 → 110.3，3 → 122.5，4 → 122.0，5 → 122.1 | 草稿接受率依次 81.4%、73.0%、62.0%、57.1%。3 和 4 很接近，5 只有一轮完整短测，保留 3 |

Windows 的 WDDM 共享内存上限会影响锁页方式。部分高驻留测试中，引擎把专家留在主机 RAM，由 CPU 处理未命中，PCIe 分流自动降到 0。仅凭缓存大小无法预测解码速度。

### Prefill 分块

| Prefill | 11,183 tokens 合并预填充速度 | 259,973 tokens 预填充耗时 | 同次长请求最低可用物理内存 |
|---|---:|---:|---:|
| 1024 | 770.9 tok/s | 未测 | — |
| 2048 | 904.8 tok/s | 229.12 秒 | 3 MiB |
| 4096 | 1,249.0 tok/s | 133.62 秒 | 1,298 MiB |
| Auto | **1,668.5 tok/s** | **103.05 秒** | 3 MiB |

以上 Headroom 为 2 GiB。11K 每档两轮，近 256K 每档一轮。4096 的 662 MiB 最低值来自另一条 248,933 token 请求。早期脚本把输入条数又当作分块参数，多跑了 32500 和 33880 两次；这些结果已剔除。308,933 token 输入超过窗口，被服务端拒绝。

### 近 256K 的内存压力

固定 Auto Prefill 和 RAM KEEP 4，输入 259,973 tokens，占窗口约 99.2%。下表按每轮请求记录，内存来自 250 ms 间隔采样。

| Headroom | 预填充秒数 | 请求期间最低可用 RAM（MiB） | 请求期间最低提交余量（MiB） |
|---|---|---|---|
| 2 GiB | 103.05 | 3 | 234 |
| 3 GiB | 102.77 / 101.86 | 147 / 1678 | 326 / 259 |
| 4 GiB | 99.67 / 105.22 | 2573 / 2532 | 305 / 267 |
| 5 GiB | 116.36 | 1777 | 167 |

4 GiB 两轮物理内存余量更一致，其中一次包含加载阶段的全程提交余量最低仅 8 MiB。全部成功检索只能说明这几次请求完成了单词找回。频繁处理接近窗口上限的输入时，4 GiB 是本机优先复测的候选。

### 桌面端编程题

| Headroom | 分段速度（tok/s） | 合并解码速度 | 端到端耗时 |
|---|---|---:|---:|
| 3 GiB | 136.0 / 148.2 | 138.8 tok/s | 30.41 秒 |
| **2.5 GiB** | **151.0 / 166.5** | **154.5 tok/s** | **27.20 秒** |

每档一次。2.5 GiB 档启动时系统可用内存更多，两档均达到专家全覆盖。166.5 是后半段 1,014 tokens 的速度，整条请求按 4,104 ÷ (20.469 + 6.090) 计算。另一次 Agent 在约 32K 上下文生成 4,120 tokens 时为 105.3 tok/s，涉及工具和历史上下文，单独记录。

## 完整专家常驻实验

完整 arena 会把约 15.91 GiB 专家权重全部放进 RAM。日常模式只需在 RAM 补齐 GPU 缺少的专家及长输入借用槽位的副本。两种模式都可能在生成期间实现零新增专家文件读取。

| 启动条件 | RAM KEEP | 结果 | 解码速度 | 生成期间最低可用 RAM |
|---|---:|---|---:|---:|
| 清理前 | 0 | 两次均回退 mmap | 144.5 / 142.3 | 3587 / 3408 MiB |
| 清理前 | 4 | mmap | 144.1 | 3440 MiB |
| 清理后 | 0 | 完整 arena，专家 SSD 层 0 GiB | 152.0 | 1787 MiB |
| 清理后 | 4 | mmap，RAM 专家 9.94 GiB | 150.3 | 6550 MiB |
| 清理后复测 | 0 | 加载期可用物理内存采样到 88 MiB，脚本主动停止 | — | — |

清理后成功的一对测试中，完整 arena 多用了约 5.97 GiB 专家内存，解码速度只高约 1.1%。复测触发内存保护，因此正式配置保留 RAM KEEP 4。

## 测试口径与复现

1. 每组重启引擎，核对实际启动参数、RAM 专家容量、GPU 槽位、长提示 lend region 和 PCIe 初值。用 Hello 生成 1 token 预热。通过本机 OpenAI 兼容的 /v1/chat/completions 接口发送单条 user 消息，temperature 设为 0，stream 开启，保留模型默认高思考模式。
2. **short** 使用以下两条提示，依次各发两次，每次 max_tokens=512。第二次可复用提示前缀。部分请求在思考阶段达到上限，数据用于吞吐量对照。

   - 请用中文详细讲解 Python 迭代器、生成器与列表的区别，包括各自适用的场景、内存开销和示例代码，写一篇 1500 字以上的教程。
   - 请给出一个完整的 Python 文件索引器实现，支持递归遍历、SQLite 增量更新、重命名和错误恢复，并解释设计取舍。

3. **code** 设 max_tokens=4120，发送下方文本。记录引擎生成的两段，分别为 3,090 和 1,014 tokens，包含思考。代码功能需另行验收。

~~~text
请用 Python 3.12 编写一个可运行的目录文件索引器，要求：
1. 递归扫描目录，把相对路径、大小、修改时间和 SHA-256 写入 SQLite。
2. 文件内容未变时跳过重新计算哈希。
3. 扫描过程支持中断后继续，单个文件出错不能影响其他文件。
4. 使用事务更新数据库，并说明如何处理文件被重命名的情况。
5. 提供命令行参数，至少支持指定扫描目录和数据库路径。
请先给出完整代码，再用简短清单说明设计要点。不要省略关键实现。
~~~

4. **11183 / 259973** 使用以下 Python 表达式生成输入，count 分别取 1750 / 33880，max_tokens 分别取 256 / 16。检查回答正文包含 AZURE，并核对引擎记录的实际 token 数与复用数。不同模板的分词长度可能变化。

~~~python
prompt = (
    'Remember the value AZURE. '
    + ' '.join('item %d.' % i for i in range(count))
    + ' What value did I ask you to remember? Reply with that word only.'
)
~~~

### 如何复算 CSV

- group 和 setting 对应本轮改动。host 是绑核策略，memory 是早期 Headroom，mtp 是 Spec，pcie 是分流策略，prefill 是分块，context 是 Headroom 2 下的长输入分块，headroom 是 Auto 下的长输入预留，desktop 是桌面端 Headroom，extreme 是 RAM KEEP。容量参数单位 GiB。
- 按 group、setting、workload 分组，run 为各组内完成该负载的顺序，part 为请求或分段序号。每个 short 含 4 行，每个 code 含 2 行，每个检索含 1 行。预热、未完成的负载和误传参数的两轮已排除。MTP 各档短测完成数依次为 2/3、2/3、2/3、1/4，PCIe Auto、0.25、0.35、0.45 依次为 2/2、2/4、2/3、2/2。部分测试由脚本的内存保护中止，后续短测放宽了脚本阈值。完成率受当时系统负载和保护策略影响。
- 解码速度 = 1000 × Σgenerated_tokens / Σdecode_ms。预填充速度 = 1000 × Σread_tokens / Σprefill_ms。草稿接受率 = Σaccepted / Σproposed。以日志毫秒整数复算，末位可能与引擎报告略有差异。端到端时间和内存最低值取自额外的客户端计时与系统采样。
- vram_free_mib、gpu_slots、experts_ram_gib、pcie_start 是启动时的快照。Auto 分流可以在运行中变化。桌面后台负载、缓存容量和模型生成路径都会影响结果。

## 参考项目

- [Strata 上游](https://github.com/Niko1221/Strata) · [本机同系列非 XT 的调优讨论](https://github.com/Niko1221/Strata/issues/9845)
- [Strata 调优指南](https://github.com/local-inference-notes/strata-tuning-guide) · [8 GB 显存中文实践](https://github.com/wiseaser/qwen4-35b-on-8gb-vram-80toks/blob/main/README.zh-CN.md)
- [RX 9070 XT 长上下文实践](https://github.com/Slocean/qwen4-35b-rx9070xt-512k) · [9070 XT 和 32 GB 内存调优](https://github.com/fuapuda/strata-qwen4-9070xt-32g) · [专家排序与性能测试](https://github.com/kaze985/qwen4-35b-strata-tuning)
