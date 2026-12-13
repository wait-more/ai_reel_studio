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

把自然语言制片任务跑到「各场景视频就绪并落盘分镜素材」。本文件由 Studio 同步到
`.opencode/skills/aireel-produce/SKILL.md`；**勿改目录名**。

**本 skill 只做桥接出片。** 拆分镜表、写提示词、具体 TTS 协议由**同级其它 skill** 负责。  
桥 HTTP **全量入口**见文末 **§11**；上面 §2–§5 是推荐主路径，不必每次都扫全表。

---

## 1. 何时用

| 用户说法 | intent | 是否建制片 Job |
|----------|--------|----------------|
| 把第14集做一下 | `episode_produce` | 是（先过 §3） |
| 只做第14集第3场 | `scene_produce` | 是（先过 §3，至少该场） |
| 第3场光太暗 / 脸崩了重做 | `scene_revise` | `revise_scene`（脚本残缺则先 §3） |
| 先出齐角色参考图 | `ref_only` | 是（建议先有分镜/角色清单） |
| 做到哪了 | `status` | 否，只读 `GET /pipeline/jobs` |
| 闲聊 / 改文案 | `other` | 否 |

可用 `POST /pipeline/parse_intent` 辅助判断。缺章节/场景号先问一句，不要空跑 Comfy。

---

## 2. 总流程（按此顺序）

```
接通桥 → 定 chapterPath → 分镜脚本完备（缺则同级 skill 补齐并落盘）
  → 判 intent → create_job → 组 graph（复用参考库）→ submit_graph
  → 轮询到终态（waiting_agent 必须回写）→ 用分镜素材路径汇报
```

`status` / 闲聊跳过出片段；已有 Job 的返修轮询不重做完备性，但**该场脚本残缺仍须先补并落盘**。

---

## 3. 阶段 A — 接通桥与路径

1. 读项目 `.aireel/pipeline/bridge.json` 的 `baseUrl`（没有则让用户打开 Studio「流水线」面板）。  
   - 一定是本机 `127.0.0.1`；多机各自跑各自的桥。  
   - 可选：`GET {baseUrl}/health`，确认 `ok`，记下 `hostId`。
2. **所有**流水线请求只打该 `baseUrl`。
3. `chapterPath` 必须是项目里**已存在**的剧本/集目录或剧本文件（绝对或相对项目根）。  
   - 禁止传还不存在的剧名字符串；先在项目树确认再 `create_job`。

---

## 4. 阶段 B — 分镜脚本完备性（出片闸门）

未完备：**禁止** `create_job` / `submit_graph` / 开 Comfy。

**完备 = 同时有：**

1. **分镜表**：已按场/镜拆好，写在该集分镜脚本里（不是只停在总剧本）。  
2. **场景提示词**：目标场次有**英文提示词 + 中文对照**（同在分镜脚本里）。

### 4.1 检查

- 在 `chapterPath` 对应目录定位分镜脚本（常见「分镜脚本」目录；以项目实际为准）。  
- 确认有拆分后的表条目，且目标场（整集=全部场；单场=该场）已带英/中提示词。  
- 缺任一 → 未完备。

### 4.2 缺失：同级 skill 补齐（顺序固定）

1. 浏览 `.opencode/skills/*/SKILL.md`（与本目录同级），识别：  
   - **分镜拆分类** → 拆表并写入分镜脚本  
   - **提示词类** → 按表写英文 + 中文对照并写回  
2. 先拆表（若缺表），再写词（若缺词）。  
3. 补齐后**重新检查**；通过才进入 §5。  
4. 找不到 skill 或仍写不出 → 说明缺什么，**不要空跑 Comfy**。

### 4.3 凡改分镜脚本必须落盘

含：同级 skill 补齐、自检 `newPrompt`、返修改词。

1. 必须写入**磁盘上的分镜脚本文件**；以再次打开能读到的为准。  
2. 只改对话 / 记忆 / Job graph **不算改完**。  
3. 落盘后再做完备性检查或继续桥请求。  
4. 未落盘不得向用户声称「已更新脚本」。

---

## 5. 阶段 C — 建 Job、组 graph、跑到终态

**仅 §4 通过后**执行（`ref_only` / 单场同理，范围缩小）。

### 5.1 建 Job

```http
POST /pipeline/create_job
{ "intent":"episode_produce", "chapterPath":"<路径>", "sceneId": null, "userBrief":"<原话>" }
```

### 5.2 Authoring：从分镜脚本组 graph

1. **以分镜脚本为准**读场/镜与英文提示词（中文对照供理解；`graph` 的 `prompt` 用英文）。  
2. 禁止在完备脚本已存在时另起口头分镜；缺脚本走 §4.2，不在本 skill 临场瞎编。  
3. **先查可复用参考**（禁止不查就全量重出；优先「参考库」，见 §7）：  
   - `GET /pipeline/assets/refs?q=...&kind=character|scene|prop`  
   - 或 `POST /pipeline/resolve_refs` `{ "refs":[...], "minScore":40 }`  
   - 并人工核对季度/全局分层，避免漏目录。  
4. 组装 `graph`（**Job 契约**，与当前绑了哪个 Comfy 模板无关）：  
   - `refs[]`：`id` `kind` `title` `prompt` `dependsOn`；可复用时加绝对 `outputPath` + `status:"ready"`，否则 `pending`、不写 `outputPath`。  
   - `shots[]`：`id` `title` `prompt` `refIds`；可选 `duration`。  
   - 生成后参考须落入正确参考库路径、规范命名，并**同步参考提示词文档**（§7）。  
   - **Comfy 模板参数不在上述键里。** 服务端按 `config.templates` 绑定跑模板，并把 `prompt` / 参考图路径 / `duration` 启发式灌进该模板未占用的暴露口。  
   - 要按暴露口精确填：`GET /pipeline/templates` → 绑定 id → `GET /pipeline/templates/<id>` → 只用当次 `fields[].id` 写可选 `inputs`（或单次 `POST /pipeline/run_template` 的 `values`/`files`）。禁止臆造 fieldId、禁止复用其它模板/旧对话的 id。  
5. 提交：

```http
POST /pipeline/submit_graph
{ "jobId","graph","storyboardDir":"<分镜脚本目录>","reuseExisting": true }
```

`storyboardDir` 推荐显式传入；成片进其下 `分镜素材/`。

### 5.3 跑与轮询

- `submit_graph` 后服务端常会自动 `run`；可再 `POST /pipeline/run_job` `{ "jobId" }`。  
- **状态只认桥返回值**；聊天里说「做完了」不算。循环 `GET /pipeline/jobs/<jobId>`：  
  | 状态 | 动作 |
  |------|------|
  | `queued` / `running` / `waiting_comfy` | 等待再轮询 |
  | `waiting_agent` + `review_refs` | 看图后必须 `submit_review_batch`（`phase:"refs"`）或 `ack_agent_step`；空 `items`=全 pass；仅崩坏才 `pass:false`+`newPrompt`，并落盘回写分镜脚本；重出参考还须按 §7 落盘+同步文档 |
  | `waiting_agent` + `review_clips` | 同样必须 `submit_review_batch`（`phase:"clips"`）或 `ack_agent_step` |
  | `succeeded` | 汇报 **`materialsDir`（分镜素材）** 路径；说明复用/新建参考；**不要**把临时 `clipsTempDir` 当交付 |
  | `failed_needs_human` / `waiting_human` | 说明原因，请用户处理；禁止假装完成 |

**禁止**在仍是 `waiting_agent` 时对用户说「已完成」。

### 5.4 返修

```http
POST /pipeline/revise_scene
{ "jobId","sceneId","feedback","newPrompt?" }
```

带了 `newPrompt` → **先/同时落盘到该场分镜脚本**再调桥。默认不重出全部参考图。完成后经 `finalize` 写回「分镜素材」并清临时成片。

---

## 6. 产物路径

| 阶段 | 位置 |
|------|------|
| 参考图 | 见 §7「参考库」 |
| 成片临时 | `.aireel/pipeline/jobs/<jobId>/clips/`（按 Job 隔离） |
| 最终成片 | `{分镜脚本目录}/分镜素材/`（`finalize` 后；文件名 `<shot.id>.<扩展名>`） |

汇报成功时只列**分镜素材**绝对路径。

---

## 7. 参考库（位置 · 命名 · 文档同步）

先看剧集**已有结构**，再决定放哪、叫什么。常见：`{剧集根目录}/参考库/`（可分全局/跨季 vs 某季子目录）；亦可能仍有旧「参考图」。

1. **位置**：同类已有文件在哪一层，新文件就进哪一层；禁止在已有参考库外另起散落目录。`refs[].outputPath` = 落盘后绝对路径。  
2. **命名**：对齐同目录已有规则与提示词文档引用；稳定可检索；改图优先同路径同名覆盖。  
3. **同步**：新出或改参考后，必须更新对应**参考提示词文档**（路径/文件名/英中说明一致）。只出图不改文档、或只改文档不落盘，都不算完成。

---

## 8. 配置（模板 · Comfy · 语音）

- 未配置模板：让用户在 Studio「流水线」面板绑定 `ref_*` / `shot_video`。  
- 多 Comfy：自动用全部已启用在线实例；多任务共用本机桶位；步骤详情可见 `并行×N · server...`。  
- **语音渠道**：`GET /pipeline/config` → `channels.voice`（面板「语音渠道」URL）。  
  - 需要配音时先读；非空则按同级语音 skill / 项目约定调用。  
  - **空 = 未配置**：勿臆造地址；需要语音则请用户填写，或跳过并在汇报写明。  
  - Studio 只存 URL，桥不代发 TTS。

---

## 9. 多机 NAS（横切）

同一项目可多机打开；**Job 按机器隔离**：

1. `GET /pipeline/jobs` 默认 `scope=mine`；非用户明确要求不用 `scope=all`。  
2. 只轮询**自己刚创建的 `jobId`**，不要扫别人的 `waiting_*`。  
3. 他机 Job 的 `run_job` / `submit_review_batch` / `revise_scene` 会 409；非用户明确接管不要 `force`。  
4. 参考库可跨机复用；临时成片按 Job 目录互不覆盖。

---

## 10. 硬性禁止（速查）

- 分镜脚本未完备就建 Job / 提交 graph / 开 Comfy  
- 改了分镜表或提示词却不落盘  
- 无视参考库结构乱建目录/随意命名；改参考不同步提示词文档  
- 不查同级 skill，在本流程临场拆镜或杜撰提示词  
- 不查 `/pipeline/assets/refs`（及参考库）就全量重出参考  
- 中途问「参考图是否满意再继续」（除非 `failed_needs_human`）  
- 每张图单独开一轮人工会话  
- 不调桥、口头说已完成（`GET` 未到 `succeeded` 不能结案）  
- `waiting_agent` 看完却不 `submit_review_batch` / `ack_agent_step`  
- 把 Job 临时 `clips` 路径当最终交付汇报  

---

## 11. 桥能力速查（附录）

主流程见 §2–§5。本节是本机 HTTP 桥**全部**入口，基址 = `bridge.json` 的 `baseUrl`（`127.0.0.1`）。  
改 Job 类接口多数字段可带 `"force": true`：**仅用户明确要接管他机任务时使用**；默认省略（他机 → 409）。

### 11.1 探活与配置

| 方法 | 路径 | 要点 |
|------|------|------|
| GET | `/health` | `ok` / `hostId` / `hostName` / `baseUrl` / `port` |
| GET | `/pipeline/config` | 只读；配音看 `channels.voice`（见 §8），其余由 Studio 面板维护 |

### 11.1b 模板 schema 与单次出片

规则：字段名只来自当次 `GET /pipeline/templates/:id` 的 `fields[].id`；禁止臆造或复用其它模板的 id。

| 方法 | 路径 | 要点 |
|------|------|------|
| GET | `/pipeline/templates` | `bindings`（角色→templateId）+ `templates[]` |
| GET | `/pipeline/templates/:id` | `nodes[]`、`fields[]`（id/label/widget/choices） |
| POST | `/pipeline/run_template` | 按 `field.id` 填 `values`/`files` 出片 |

```json
{
  "templateId": "<id>",
  "destDir": "<绝对目录>",
  "preferredName": "out",
  "values": { "<fieldId>": "<标量>" },
  "files": { "<fieldId>": "<本地绝对路径>" },
  "enabledByNode": { "<nodeId>": true },
  "prompt": "<可选启发式>",
  "imagePaths": ["<可选启发式>"],
  "audioPaths": ["<可选启发式>"],
  "duration": 5.0
}
```

成功：`{ "ok": true, "outputPath": "..." }`。语音仍用 `channels.voice`。

### 11.2 Job 列表与快照

| 方法 | 路径 | 要点 |
|------|------|------|
| GET | `/pipeline/jobs?scope=mine\|all` | 默认 `mine`。返回 `jobs[]`（含 `mine`）、本机 `hostId` |
| GET | `/pipeline/jobs/:id` | 快照：见下表 |

快照常用字段：

| 字段 | 含义 |
|------|------|
| `job` / `graph` | 账本与分镜图 |
| `running` / `localRunning` | 本进程是否在驱动 |
| `mine` / `hostId` | 是否本机任务；响应里的 `hostId` 为本机 id |
| `scriptRoot` / `refsDir` | 剧本根、参考图目录（多为参考库） |
| `storyboardRoot` / `materialsDir` | 分镜脚本根、**最终**分镜素材目录 |
| `clipsTempDir`（兼旧名 `clipsDir`） | Job **临时**成片，勿当交付 |
| `workdirError` | 目录解析失败时仍可能返回 job，便于 cancel/delete |

### 11.3 参考图

| 方法 | 路径 | 要点 |
|------|------|------|
| GET | `/pipeline/assets/refs?q=&kind=&limit=` | 扫描可复用图；`kind`=`character\|scene\|prop` |
| POST | `/pipeline/resolve_refs` | body：`refs[]`、`minScore`（默认 40）→ `matches[]` |

`submit_graph` 在 `reuseExisting:true`（默认）时还会再自动挂接一轮；Agent 仍应先主动查 refs。

### 11.4 意图与出片主链

| 方法 | 路径 | body 要点 |
|------|------|-----------|
| POST | `/pipeline/parse_intent` | 辅助解析章节/场景（可选） |
| POST | `/pipeline/create_job` | `intent`、`chapterPath`、`sceneId?`、`userBrief` → 含 `job`、`refsDir`、`clipsTempDir`、`materialsDir` |
| POST | `/pipeline/submit_graph` | `jobId`、`graph`、`storyboardDir?`、`reuseExisting?`、`force?` |
| POST | `/pipeline/run_job` | `jobId`、`force?` |
| POST | `/pipeline/submit_review_batch` | `jobId`、`phase`=`refs\|clips`、`items?`（空=全 pass）、`force?` |
| POST | `/pipeline/ack_agent_step` | `jobId`、`force?`；等价当前 `waiting_agent` 阶段全 pass（authoring 不能空 ack） |
| POST | `/pipeline/revise_scene` | `jobId`、`sceneId`、`feedback`、`newPrompt?`、`force?` |

### 11.5 取消与删除

| 方法 | 路径 | 要点 |
|------|------|------|
| POST | `/pipeline/cancel_job` | `jobId`、`force?`；取消未终态任务 |
| POST | `/pipeline/delete_job` | `jobId`、`force?`；删账本与临时 clips，**不删**参考库/分镜素材 |

用户要停掉或清掉本机（或明确接管的他机）任务时用这两条；出片主路径不必每次调用。
