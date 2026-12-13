---
name: aireel-produce
description: >-
  用 AIReel Studio 本机流水线桥做自然语言制片：整集/单场出片、复用已有参考图、
  批量自检与场景返修。用户说「制作第N集」「只做第X场」「脸崩了重做」时使用。
  出片前须先具备完整分镜脚本（分镜表 + 场景提示词）；缺失时先走同级分镜/提示词 skill。
metadata:
  source: aireel-studio
  managed: "true"
---

# aireel-produce

用 AIReel Studio 本机流水线桥，把自然语言制片任务跑到「各场景视频就绪并落盘分镜素材」。

本文件由 AIReel Studio 在打开项目时同步到 `.opencode/skills/aireel-produce/SKILL.md`；请勿改目录名。

## 何时使用

用户说「帮我把第14集制作一下」「只做第3场」「第5场脸崩了重做」「做到哪了」等。

## 前置

1. 读取项目 `.aireel/pipeline/bridge.json` 的 `baseUrl`（没有则让用户打开 Studio「流水线」面板）。  
   - `baseUrl` 一定是本机 `127.0.0.1`：**不会打到别的机器**；多机各自跑各自的 Studio 桥即可。  
   - 可选：先 `GET {baseUrl}/health`，确认 `ok` 且记下返回的 `hostId`。
2. 所有请求打到该 `baseUrl`（仅本机 loopback）。
3. **`chapterPath` 必须是项目里已经存在的剧本/集目录或其中的剧本文件**（绝对路径或相对项目根）。  
   - **禁止**传还不存在的剧名字符串（服务端也不会在项目根新建剧名文件夹；对不上会直接报错）  
   - 先在项目树里确认真实路径再 `create_job`
4. **整集 / 单场出片前，必须先通过「分镜脚本完备性」检查**（见下一节）。未完备时禁止 `create_job` / `submit_graph`。

## 分镜脚本完备性（出片闸门）

出参考图 / 成片之前，对应剧集必须已有**完整分镜脚本**。完整 = 同时具备：

1. **分镜表**：已按场/镜拆好，写在该集的分镜脚本里（不是只停在总剧本）。  
2. **场景提示词**：各场/镜有可用的**英文提示词 + 中文对照**（同样落在分镜脚本里）。

### 检查

- 在 `chapterPath` 对应剧集目录下定位分镜脚本（常见为「分镜脚本」目录或同级约定路径；以项目实际结构为准）。  
- 打开脚本确认：有拆分后的分镜表条目，且目标场次（整集则全部场；单场则该场）已带英文提示词与中文对照。  
- **缺任一则未完备**，不要进入流水线 Job。

### 缺失时：先用同级相关 skill 补齐

本 skill 只负责桥接出片；**拆分镜表 / 写提示词**由项目 `.opencode/skills/` 下与本目录**同级**的其它 skill 完成。

1. 浏览 `.opencode/skills/*/SKILL.md`（与 `aireel-produce` 同级），按 `name` / `description` / 正文识别：  
   - **分镜拆分类**：把剧本拆成场/镜表并写入分镜脚本  
   - **提示词类**：依据分镜表写英文提示词及中文对照并写回分镜脚本  
2. **顺序固定**：  
   1. 若缺分镜表 → 先按分镜拆分类 skill 做完，确认分镜表已进分镜脚本  
   2. 若缺提示词（或表有、词没有）→ 再按提示词类 skill，基于已拆分镜表补英文 + 中文对照  
3. 补齐后**重新做完备性检查**；通过后才继续下面的流水线步骤。  
4. 同级找不到可用 skill、或按 skill 仍无法写出完整脚本时：向用户说明缺什么、卡在哪一步，**不要空跑 Comfy**。

### 分镜脚本改动必须落盘（重要）

凡涉及分镜表、场/镜提示词、中文对照的**新增或修改**（含同级 skill 补齐、自检 `newPrompt`、返修改词）：

1. **必须写入磁盘上的分镜脚本文件**（保存/覆盖对应 md 等），以项目里能再次打开读到的内容为准。  
2. **禁止**只在对话、记忆或 Job graph 里改了提示词，却不写回分镜脚本——那不算改完，后续重跑/别的机器/人工打开都会对不上。  
3. 落盘后再做完备性检查或 `submit_graph`；自检/返修若改了词，**同步回写分镜脚本**后再继续桥请求。  
4. 向用户汇报「已改提示词 / 已补分镜」时，须已完成落盘；未落盘不得声称已更新脚本。

`status` / 闲聊 / 已有 Job 上的返修轮询不受本闸门阻塞；但 **`scene_revise` 若该场分镜脚本本身残缺，仍应先补脚本并落盘再返修**。

## 多机共用同一 NAS 项目（重要）

同一项目目录可被多台机器同时打开；**任务必须按机器隔离**，否则查进度会串台。

1. `GET /pipeline/jobs` **默认只返回本机创建的 Job**（`scope=mine`）。不要用 `scope=all` 除非用户明确要看全局。
2. 每个 Job 带 `hostId`；`create_job` 后只轮询**你刚创建的那个 `jobId`**，不要扫列表里别人的 `waiting_*` 去自检/续跑。
3. 对带其它 `hostId` 的 Job 调 `run_job` / `submit_review_batch` / `revise_scene` 会被拒绝（409）。不要强行 `force`，除非用户明确说要接管他机任务。
4. 参考图目录仍可跨机复用；临时成片在各自 Job 目录下，互不覆盖。

## 产物路径（硬约定）

| 阶段 | 位置 | 说明 |
|------|------|------|
| 参考图 | 见下「参考库」 | 以剧集**已有目录结构**为准；常见在 `{剧集根目录}/参考库/` |
| 成片临时 | `.aireel/pipeline/jobs/<jobId>/clips/` | **按 Job 隔离**，避免多任务同名互相覆盖 |
| 最终成片 | `{分镜脚本目录}/分镜素材/` | **全部生成并验收完成后**由 `finalize` 自动落盘；落盘后清理该 Job 临时 `clips/` |

- **分镜脚本目录**：`submit_graph` 的 `storyboardDir`（推荐显式传入）；未传则回退为 `chapterPath` 解析出的工作目录。
- 最终文件名：`<shot.id>.<原扩展名>`（如 `s03.mp4`）。
- 汇报成功时，列出的是 **分镜素材** 下的绝对路径，不是临时目录。

## 参考库：位置、命名与提示词同步（重要）

参考图**不要想当然落到随便一个「参考图」文件夹**。先看当前剧集（及剧集根）已有结构，再决定存放位置与文件名。

### 位置

1. **先勘察**：在剧集根 / 季度目录下找已有参考物料（常见名：`参考库`；亦可能仍有旧的 `参考图`）。以**已存在且在用的树**为准。  
2. **默认约定**：多数项目在 **`{剧集根目录}/参考库/`** 下。其下常再分：  
   - **全局 / 跨季**参考（角色定妆、常驻场景、通用道具等）  
   - **某季度 / 某阶段**子目录（仅本季造型、本季场景等）  
3. 新建参考时：同类已有文件在哪一层，新文件就进哪一层；**禁止**在已有「参考库」体系外再平行造一套散落目录。  
4. `graph.refs[].outputPath` 必须是落盘后的**绝对路径**（指向参考库内真实文件）。

### 命名

1. **对齐已有命名规范**：先读同目录已有文件名（及旁路提示词文档里的引用），新图沿用同一套规则（如角色 id、场景 id、造型后缀、扩展名大小写等）。  
2. 文件名应稳定、可检索，便于 `GET /pipeline/assets/refs` / `resolve_refs` 命中；避免空格乱码、一次性「新图1.png」、与提示词文档对不上的随便名。  
3. 修改/覆盖某参考时：优先**同路径同文件名**更新，避免同实体多份无名副本。

### 与提示词文档同步

1. **生成新参考**或**改某张参考**（含自检 `newPrompt` 重出、定妆替换）后：必须**同步更新对应的参考提示词文档**（项目里记录该角色/场景/道具提示词的 md 等，以现有文档位置为准）。  
2. 文档中的路径、文件名、英文提示词/中文说明与磁盘文件保持一致；**只出图不改文档、或只改文档不落盘图片，都不算完成**。  
3. 向用户汇报「已更新参考」时，须已完成：图片落盘到正确参考库路径 + 提示词文档已写回。

## 意图路由

先判 intent（也可用 `POST /pipeline/parse_intent`）：

| intent | 例子 | 动作 |
|--------|------|------|
| `episode_produce` | 把第14集做一下 | 先过「分镜脚本完备性」，再整集 Job |
| `scene_produce` | 只做第14集第3场 | 先过完备性（至少该场），再单场景 Job |
| `scene_revise` | 第3场光太暗 | 该场脚本残缺则先补；再 `revise_scene` |
| `ref_only` | 先出齐角色参考图 | 仍建议先有分镜/角色清单；建 Job 后只推到 refs 通过 |
| `status` | 做到哪了 | 只读 `GET /pipeline/jobs` |
| `other` | 闲聊/改文案 | 不建制片 Job |

缺章节/场景号时先问一句澄清，不要空跑 Comfy。

## 整集 / 单场景剧本

**仅在「分镜脚本完备性」通过之后**执行：

1. `POST /pipeline/create_job`  
   `{ "intent":"episode_produce", "chapterPath":"<相对或绝对章节路径>", "sceneId": null, "userBrief":"<原话>" }`
2. **authoring（你来做）——从已有分镜脚本组装 graph，并先找已有参考图**  
   - **以分镜脚本为准**读取场/镜表与英文提示词（中文对照供你理解与汇报；提交 graph 的 `prompt` 用英文制片提示词）  
   - **禁止**在完备脚本已存在时再另起一套口头分镜；缺脚本应走上一节同级 skill，而不是在本 skill 里临场瞎编  
   - **先查可复用参考图**（禁止不查就全量重出；优先在剧集「参考库」树下找）：  
     - `GET /pipeline/assets/refs?q=<角色或场景名>&kind=character|scene|prop`  
     - 或对拟定的 refs 调 `POST /pipeline/resolve_refs`  
       `{ "refs":[{"id","kind","title","prompt"?}], "minScore":40 }`  
     - 同时按上一节「参考库」人工核对目录，避免漏掉季度/全局分层  
   - 组装 `graph`：`refs[{id,kind,title,prompt,dependsOn,outputPath?,status?}]`、`shots[{id,title,prompt,refIds}]`  
   - **命中已有图时**：把参考库内绝对路径写入 `refs[].outputPath`，并设 `status:"ready"`（可附 `reviewNote` 说明来源）  
   - **未命中的**才留 `status:"pending"`、不写 `outputPath`，交给 Comfy 生成；生成后须落到正确「参考库」路径、**规范命名**，并**同步更新对应参考提示词文档**  
   - `POST /pipeline/submit_graph`  
     `{ "jobId","graph","storyboardDir":"<分镜脚本目录>","reuseExisting": true }`  
     （`storyboardDir` 应指向分镜脚本所在目录；最终成片会进其下 `分镜素材/`。`reuseExisting` 默认 true。）
3. `submit_graph` 成功后服务端会自动 `run`；也可再调 `POST /pipeline/run_job` `{ "jobId" }` 保险。
4. **循环直到终态（状态只认桥返回值，聊天里说「做完了」不算）**  
   - `GET /pipeline/jobs/<jobId>`  
   - `waiting_comfy` / `running` / `queued`：等待再轮询  
   - `waiting_agent` + `currentStepId=review_refs`：看完参考图后**必须**回写，任选其一：  
     - `POST /pipeline/submit_review_batch`  
       `{ "jobId","phase":"refs","items":[{"id","pass", "note","newPrompt"?}] }`  
       （`items` 可省略/空数组 = 全部 pass）  
     - 或 `POST /pipeline/ack_agent_step` `{ "jobId" }`（等价于当前阶段全 pass）  
     - 只有崩坏/错主体才显式 `pass:false` 并给 `newPrompt`；**若改了词，同时落盘回写分镜脚本**；重出/替换参考图后还须按「参考库」规范落盘并**同步参考提示词文档**  
   - `waiting_agent` + `review_clips`：同样必须 `submit_review_batch`（`phase:"clips"`）或 `ack_agent_step`  
   - **禁止**在仍是 `waiting_agent` 时对用户说「已完成」  
   - `succeeded`：用中文汇报 **`materialsDir`（分镜素材）** 下的 clips 路径清单，并说明哪些参考图是复用的、新参考落在参考库哪条路径；不要把临时 `clipsTempDir` 当成最终交付  
   - `failed_needs_human` / `waiting_human`：说明原因，请用户处理，禁止假装完成

## 返修

`POST /pipeline/revise_scene`  
`{ "jobId","sceneId","feedback","newPrompt?" }`  
然后同样轮询到 `succeeded`。若带了 `newPrompt`，**先/同时把新提示词落盘到该场分镜脚本**，再调桥。返修默认不重出全部参考图，只动该场景视频（除非你在 graph 里把相关 ref 标成 failed/pending）。返修完成后同样经 `finalize` 写回「分镜素材」并清理临时成片。

## 硬性禁止

- **分镜脚本未完备（缺分镜表或缺英文/中文对照提示词）就 `create_job` / `submit_graph` / 开 Comfy**
- **改了分镜表/提示词却不落盘到分镜脚本文件**（只改对话、记忆或 Job graph 不算数）
- **无视剧集已有「参考库」结构，乱建目录 / 随意文件名；或新出/改参考却不同步参考提示词文档**
- 不查同级 skill、自己在制片流程里临场拆镜或杜撰提示词（应先走分镜/提示词 skill）
- 中途问「请确认参考图是否满意再继续」（除非 `failed_needs_human`）
- 每张图单独开一轮人工会话
- **不查 `/pipeline/assets/refs`（及参考库目录）就对已有角色/场景全部重出**
- 不调桥、只在聊天里口头说「已生成 / 已完成」（`GET` 未到 `succeeded` 就不能结案）
- `waiting_agent` 看完图却不调 `submit_review_batch` / `ack_agent_step` 就结束
- 把 `.aireel/pipeline/jobs/.../clips` 临时路径当作最终交付路径汇报给用户

## 配置提示

若 Job 报「未配置模板」，让用户在 Studio「流水线」面板绑定 `ref_*` / `shot_video` 模板。

多 Comfy 实例：Studio 会自动用全部已启用且在线的实例并行生成；多任务共用本机桶位；你无需也不应只盯一台。步骤详情里会出现 `并行×N · server...`。

### 语音渠道

- 配置项：`GET /pipeline/config` → `channels.voice`（流水线面板「语音渠道」URL）。  
- 需要配音 / TTS 时**先读该字段**；非空则按项目约定对该 URL 发起语音生成（具体请求体以同级语音相关 skill 或项目文档为准）。  
- **空字符串 = 未配置**：不要臆造地址；若本集流程需要语音，向用户说明到 Studio 流水线面板填写，或跳过语音并在汇报里写明。  
- Studio 只保存 URL，不在桥内代发 TTS；落盘路径与命名仍遵循项目已有音频/物料约定。
