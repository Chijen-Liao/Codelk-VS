# Codelk-VS 使用手冊

本文件說明 Codelk-VS 的安裝、設定、啟動、全域安裝、模型清單同步、關閉工具署名與打包方式。專案定位與設計原則請見 [../README.md](../README.md)，檔案架構請見 [architecture.md](architecture.md)。

---

## 目錄

1. [前置軟體需求](#1-前置軟體需求)
2. [一鍵初始化（專案隔離模式）](#2-一鍵初始化專案隔離模式)
3. [啟動與使用方式](#3-啟動與使用方式)
4. [一鍵套用設定（privacy-settings.conf）](#4-一鍵套用設定privacy-settingsconf)
5. [`/model` 可用模型清單（sync-models.ps1）](#5-model-可用模型清單sync-modelsps1)
6. [關閉 AI 工具的共同作者標記](#6-關閉-ai-工具的共同作者標記)
7. [全域使用者設定（可選，非隔離模式）](#7-全域使用者設定可選非隔離模式)
8. [打包基本框架（發布用）](#8-打包基本框架發布用)

---

## 1. 前置軟體需求

請確認本機已安裝 **VS Code** 與 **Node.js**（Codex 與 Gemini CLI 需要），並打開 PowerShell 安裝對應的 CLI 工具：

```powershell
# 1. 安裝 Claude Code（Windows 原生安裝，無需依賴 Node.js 且自動更新更穩定）
irm https://claude.ai | iex

# 2. 全域安裝 OpenAI Codex 與 Gemini CLI
npm install -g @openai/codex @google/gemini-cli
```

*(提示：若國內網路安裝 npm 套件較慢，可在後方加上 `--registry=https://registry.npmmirror.com` 加速；同時建議於 VS Code 安裝 **Claude Code**、**Codex** 與 **Gemini CLI Companion** 擴充套件。)*

---

## 2. 一鍵初始化（專案隔離模式）

下載或 Clone 本專案後，在專案根目錄打開 PowerShell 執行：

```powershell
.\apply-settings.ps1
```

它會先把 `templates\` 內的範本產出為正式設定檔（已存在的檔案不會被覆蓋），再依 `privacy-settings.conf` 套用值。第一次執行時若還沒有 `privacy-settings.conf`，會自動從範本建立並提示你填寫。

接著編輯根目錄的 `privacy-settings.conf`（集中在單一檔案，不需逐一修改各設定檔）：

* **`#Claude` 區段**：`ANTHROPIC_BASE_URL`、`ANTHROPIC_AUTH_TOKEN`、`ANTHROPIC_MODEL` → 寫入 `.claude/settings.json`。
* **`#Codex` 區段**：`base_url`、`model` → 寫入 `.codex/config.toml`；`CODELK_API_KEY` → 寫入 `start-codex.ps1` 與 `start-vs-code.ps1`。
* **`#Gemini` 區段**：`GOOGLE_GEMINI_BASE_URL`、`GEMINI_API_KEY`、`GEMINI_MODEL` → 寫入 `.env` 與 `.gemini/settings.json`。

填好後再執行一次 `.\apply-settings.ps1` 即完成所有設定檔。

---

## 3. 啟動與使用方式

### 方式 A：啟動完整 VS Code 開發環境（推薦）

> **⚠️ 注意**：腳本偵測到任何 VS Code 視窗執行中會直接報錯退出——新視窗會附掛到既有主進程並繼承**它的**環境變數，導致 `CODEX_HOME`、`CODELK_API_KEY`、`CLAUDE_CONFIG_DIR` 與 `GEMINI_CLI_HOME` 沒有生效。請先完全關閉所有 VS Code 視窗再執行。另外本腳本會呼叫 `code` 指令定位 `Code.exe`，請確認 VS Code 已加入 PATH（安裝時勾選「Add to PATH」）。腳本以 `CreateProcessW` 搭配 `DETACHED_PROCESS`（並先呼叫 `FreeConsole()` 脫離 console）啟動 `Code.exe`：同時做到**繼承環境變數**且**不附著於當前 console**，因此 PowerShell 視窗會正常自動關閉。僅加 `DETACHED_PROCESS` 仍不夠——`Code.exe` 還是會附著到啟動腳本的 console，導致視窗不關；**不可**改回 `Start-Process`（會讓 VS Code 附著 console，視窗不關）或 `Invoke-CimMethod Win32_Process Create`（經 WmiPrvSE 啟動，不繼承環境變數）。

```powershell
.\start-vs-code.ps1
```

腳本會為 VS Code 主進程設定三個工具的隔離環境變數，讓側邊欄擴充套件與內建終端機都使用專案目錄內的設定：

| 工具 | 環境變數 | 指向 |
|---|---|---|
| Claude Code | `CLAUDE_CONFIG_DIR` | `.claude` |
| OpenAI Codex | `CODEX_HOME`、`CODELK_API_KEY` | `.codex`、conf 中的 Codex 金鑰 |
| Gemini CLI | `GEMINI_CLI_HOME` | 專案根目錄（設定與 `.env` 皆在此） |

* **Claude Code & Codex**：直接點擊 VS Code 左側邊欄圖示即可開始對話。
* **Gemini CLI**：在 VS Code 中按 `` Ctrl+` `` 開啟內建終端機，直接輸入 `gemini` 啟動（首次啟動可輸入 `/ide enable` 連接編輯器 Diff 預覽）。
* 透過腳本啟動後，可再於 VS Code 內開多個視窗（`File → New Window`），它們共用同一個主進程與同一組隔離環境變數；但**不要**在這個主進程中開啟其他一般專案，否則那些專案也會套用 Codelk-VS 的隔離環境變數。要開一般專案時，請先完全關閉這個隔離的 VS Code 實例。

### 方式 B：獨立啟動單一終端機 CLI

若無需開啟完整編輯器，可直接透過對應腳本在終端機啟動獨立隔離工作階段：

```powershell
# 啟動獨立 Claude Code
.\start-claude.ps1

# 啟動獨立 OpenAI Codex
.\start-codex.ps1

# 啟動獨立 Gemini CLI
.\start-gemini.ps1
```

---

## 4. 一鍵套用設定（privacy-settings.conf）

所有金鑰與端點集中在根目錄的 `privacy-settings.conf`（格式：`#Claude` / `#Codex` / `#Gemini` 區段，每行 `KEY=值`）。不需要手動複製——`apply-settings.ps1` 第一次執行時若找不到 conf 會自動從 `templates\privacy-settings.conf.example` 建立。

執行 `apply-settings.ps1` 會先把 `templates\` 的範本產出為正式設定檔（僅建立不存在的檔，不動既有檔），再把 conf 內的值寫入所有對應檔案：

```powershell
.\apply-settings.ps1               # 產出範本 + 套用並寫入 + 同步 /model 清單（自動備份 *.bak）
.\apply-settings.ps1 -Preview      # 只顯示變更，不寫入
.\apply-settings.ps1 -NoBackup     # 不做 *.bak 備份
.\apply-settings.ps1 -SkipModels   # 不同步 /model 清單
```

| conf 區段 | key | 目標檔案與欄位 |
|---|---|---|
| `#Claude` | `ANTHROPIC_BASE_URL` / `ANTHROPIC_AUTH_TOKEN` / `ANTHROPIC_MODEL` | `.claude/settings.json` → `env.*` |
| `#Codex` | `base_url` | `.codex/config.toml` → `[model_providers.codelk].base_url` |
| `#Codex` | `model` | `.codex/config.toml` → 頂層 `model` |
| `#Codex` | `CODELK_API_KEY` | `start-codex.ps1` 與 `start-vs-code.ps1` → `$env:CODELK_API_KEY` |
| `#Gemini` | `GOOGLE_GEMINI_BASE_URL` / `GEMINI_API_KEY` / `GEMINI_MODEL` | `.env` → 同名變數 |
| `#Gemini` | `GEMINI_MODEL` | `.gemini/settings.json` → `model.name` |
| `#Models` | `auto` / `CLAUDE_MODELS` / `CODELK_MODELS` / `GEMINI_MODELS` | `/model` 清單，見下節 |

**防呆與特性：**

* 佔位符值（`sk-xxxxxxxx`、含中文如 `sk-你的Key`、含 `xxxx`/`your`/`placeholder`）會自動跳過，除非加上 `-IncludePlaceholders`。
* 目標檔不存在時會自動從 `templates\<相對路徑>.example` 建立；即使 `start-claude.ps1`、`start-gemini.ps1` 沒有 conf 驅動的值，執行時也會一併產出。
* 既有的正式檔不會被範本覆蓋；只會更新 conf 驅動的欄位。
* 只替換對應欄位，其餘設定（如 `CLAUDE_CODE_MAX_CONTEXT_TOKENS`、`[features]`、`.env` 註解）原樣保留；重複執行具冪等性。
* 輸出時金鑰會遮蔽顯示（只露前後 4 碼）；寫入前會產生 `*.bak` 備份。
* `privacy-settings.conf` 含金鑰，已被 `.gitignore` 排除，不會進 Git；只有 `templates\` 內的 `.example` 範本會進版控與發布 zip。

---

## 5. `/model` 可用模型清單（sync-models.ps1）

`apply-settings.ps1` 結束時會呼叫 `sync-models.ps1`，把三個 CLI 的 `/model` 選單補上中轉站實際提供的模型：

| 工具 | 寫入的設定 |
|---|---|
| Claude | `.claude/settings.json` → `modelPicker.replaceBuiltInOptions: true` + `options: [{model, label?}]` |
| Codex | `.codex/models.codelk.json`（過濾後完整 catalog）+ `.codex/config.toml` 的 `model_catalog_json = "models.codelk.json"`（相對 `CODEX_HOME`） |
| Gemini | `.gemini/settings.json` → `experimental.dynamicModelConfiguration: true` + `modelConfigs.modelDefinitions.<id>` |

`#Models` 區段決定模型來源，優先順序如下：

1. **手寫**：`CLAUDE_MODELS` / `CODELK_MODELS` / `GEMINI_MODELS` 有值就使用，不連網。格式為逗號分隔，可加顯示名稱 `id=顯示名稱`（例：`gemini-4-neon=Gemini 4 Neon`）。
2. **自動**：清單為空且 `auto=true`（預設）時，向該工具**自己的中轉站**查詢 `/v1/models`（Bearer 或 x-api-key）與 `/v1beta/models`（x-goog-api-key），只保留對應家族（Claude→`claude/opus/sonnet/haiku/fable`、Codex→`gpt-*/o*/codex`、Gemini→`gemini/gemma/learnlm`）；若該站只提供單一家族，則全部採用。
3. **預設**：抓不到（如 aihub 無列表端點）或清單空時，退回該工具在 conf 的預設模型，至少 `/model` 看得到目前模型。

`auto=false` 可完全停用自動抓取，只用手寫清單或預設模型。範例：

```ini
#Models
auto=true
CLAUDE_MODELS=deepseek-v4.1-flash-ext=DeepSeek V4.1,claude-opus-5-5=Opus 5.5
CODELK_MODELS=
GEMINI_MODELS=
```

**注意**：Claude 的 `modelPicker` 只被 user／managed／`--settings` 接受；在專案隔離模式中因 `CLAUDE_CONFIG_DIR=.claude`，`.claude/settings.json` 就等同 user 設定，故有效。

---

## 6. 關閉 AI 工具的共同作者標記

* **Claude Code**：`.claude/settings.json` 的 `attribution` 設為 `{"commit": "", "pr": "", "sessionUrl": false}`，Claude 不會在 commit 加入 `Co-Authored-By`、也不在 PR 加入署名或 session URL。`install-global.ps1` 亦會把同一設定寫入 `%USERPROFILE%\.claude\settings.json`。
* **Codex／Gemini**：這兩套 CLI 目前沒有關閉署名的設定鍵，因此改用各自的指示檔，在 commit message 與 PR 描述中禁止任何 `Co-Authored-By:`／`Generated with ...` 等工具署名（含 Claude、Codex、Gemini 及其他工具）。治理規則只寫在單一 `AGENTS.md`，其餘指示檔只是指向它的薄包覆（避免多份規則各自漂移）：
  * 專案隔離模式：`AGENTS.md`（根目錄，唯一治理來源）；`CLAUDE.md`、`GEMINI.md`（根目錄）皆為薄包覆，以 `@AGENTS.md` 匯入內容。各工具目錄（`.claude/`、`.codex/`、`.gemini/`）不再放置指示檔副本。
  * 全域模式：`%USERPROFILE%\.codex\AGENTS.md`（唯一治理來源，含 no-attribution 區塊）；`%USERPROFILE%\.claude\CLAUDE.md` 與 `%USERPROFILE%\.gemini\GEMINI.md` 為薄包覆，指向 `../.codex\AGENTS.md`。
  * 內容包在 `<!-- CODELK-VS: no-attribution:start -->` 與 `<!-- CODELK-VS: no-attribution:end -->` 標記之間；`install-global.ps1` 重跑時只替換此區塊、保留既有內容，`-Uninstall` 也只移除此區塊（及薄包覆區塊）而不刪除使用者自己新增的內容。

---

## 7. 全域使用者設定（可選，非隔離模式）

若你希望**任何資料夾**直接輸入 `claude`、`codex`、`gemini`，或直接點擊 VS Code 側邊欄圖示就套用同一組中轉站與金鑰（不需 `start-*.ps1`），可改用全域安裝腳本。它與專案隔離模式**互不衝突**：同一個 `privacy-settings.conf` 驅動，但寫入的是目前 Windows 使用者的家目錄。代價是所有專案共用端點與金鑰，對話紀錄與快取也會回到 `~/.claude`、`~/.codex`、`~/.gemini`。

```powershell
.\install-global.ps1               # 安裝 / 更新全域使用者設定
.\install-global.ps1 -Preview      # 只顯示變更，不寫入
.\install-global.ps1 -Uninstall    # 還原檔案與環境變數（依 manifest 記錄）
.\install-global.ps1 -Uninstall -Preview   # 預覽卸載動作
.\install-global.ps1 -Uninstall -Force     # 即使安裝後又改過，也強制還原
```

| conf 區段 | 目標位置 |
|---|---|
| `#Claude` | `%USERPROFILE%\.claude\settings.json` → `env.*` |
| `#Codex` | `%USERPROFILE%\.codex\config.toml` → 頂層 `model`、`model_provider`（補為 `codelk`）、`[model_providers.codelk]` 的 `base_url`／`env_key`（區段不存在時自動附加） |
| `#Codex` | 使用者環境變數 `CODELK_API_KEY`（User scope，非 `setx`） |
| `#Gemini` | `%USERPROFILE%\.gemini\settings.json` → `model.name` |
| `#Gemini` | `%USERPROFILE%\.gemini\.env` → `GOOGLE_GEMINI_BASE_URL` / `GEMINI_API_KEY` / `GEMINI_MODEL` |
| `#Models` | 同上節規則，寫入 `%USERPROFILE%\.claude\settings.json`、`%USERPROFILE%\.codex\models.codelk.json` + `config.toml`、`%USERPROFILE%\.gemini\settings.json` |
| 固定 | `%USERPROFILE%\.claude\settings.json` → `attribution` 設為關閉署名 |
| 固定 | `%USERPROFILE%\.codex\AGENTS.md` → 禁止任何工具署名的指示區塊（唯一治理來源）；`%USERPROFILE%\.claude\CLAUDE.md`、`%USERPROFILE%\.gemini\GEMINI.md` → 指向 `../.codex\AGENTS.md` 的薄包覆 |

**特性與注意事項：**

* **合併而非覆蓋**：既有檔案只更新上表欄位，其餘設定（`theme`、`CLAUDE_CODE_MAX_CONTEXT_TOKENS`、`[features]` 等）原樣保留；重複執行具冪等性。若既有 JSON 無法解析會回報 `ERROR` 並略過該檔。
* **可還原**：安裝前會把既有檔案備份到 `%USERPROFILE%\.codelk-vs-global\backup\`，並以 `manifest.json` 記錄每個檔案的「原本是否存在、備份檔名、安裝後內容的 SHA-256」與環境變數的舊值／安裝值雜湊。`-Uninstall` 會還原舊檔、刪除安裝時新建的檔案，並還原／移除 `CODELK_API_KEY`。
* **卸載保護**：若某檔案或環境變數在安裝後又被手動修改（目前值對不上 manifest 記錄的安裝雜湊），`-Uninstall` 會顯示 `WARN`、保留該項目，並保留 manifest 後結束（標示 `Uninstall incomplete`）。加 `-Uninstall -Force` 才會強制覆蓋。舊版 manifest 沒有雜湊欄位時照舊還原。
* **環境變數需重啟**：`CODELK_API_KEY` 以 User 環境變數寫入，已開啟的 VS Code 與終端機抓不到，必須全部關閉重開；純檔案設定（Claude、Gemini）即時生效。
* **專案設定優先**：之後若開啟帶 `.claude/settings.json` 的 Codelk-VS 專案，該專案的值會蓋過全域使用者設定，這是 Claude Code 的優先順序設計。
* **金鑰存放**：金鑰以明文存於使用者家目錄；不放心的話，可加 `-NoBackup` 避免備份也含金鑰（但卸載時將無法還原舊檔）。
* `-TargetHome <路徑>` 可把設定寫入其他資料夾以便測試；`-SkipEnvVar` 可略過環境變數；`-SkipModels` 可略過模型清單同步；`-IncludePlaceholders` 可強制寫入佔位符值。

---

## 8. 打包基本框架（發布用）

要把這套框架乾淨地分享出去（只含範本與設定、不含任何金鑰與執行期資料），可在專案根目錄執行：

```powershell
.\package-framework.ps1
```

打包結果會輸出到 `dist\Codelk-VS-framework-<版本>.zip`（版本取自根目錄 `VERSION` 檔），內含：

* `.gitignore`、`README.md`、`VERSION`、`framework.json`、`docs\*.md`、`package-framework.ps1`、`apply-settings.ps1`、`install-global.ps1`、`sync-models.ps1`、`.codelk\.gitkeep`
* `templates\` 內全部 `.example` 範本：`privacy-settings.conf.example`、`.env.example`、`start-*.ps1.example`、`.claude/settings.json.example`、`.gemini/settings.json.example`、`.codex/config.toml.example`、`CLAUDE.md.example`、`AGENTS.md.example`、`GEMINI.md.example`

`VERSION` 是框架版本唯一來源（語意化版本 `MAJOR.MINOR.PATCH`）；`framework.json` 每次打包自動產生，記錄框架名稱、版本、來源 git commit（`sourceCommit`）、工作區是否有未提交變更（`sourceDirty`）與打包時間（`packagedAt`）。下游實例從 zip 解壓後會帶著這兩個檔，藉此追溯自己自哪一版框架播種。

### 發版程序

每次發布新版本依序執行：

1. 更新根目錄 `VERSION`（改模板或腳本行為 → `MINOR`；只改文件 → `PATCH`；破壞相容 → `MAJOR`）。
2. `git commit` 該版本的所有變更（工作區需乾淨，`sourceDirty` 才會是 `false`）。
3. `git tag v<版本>`（例：`git tag -a v0.1.0 -m "Codelk-VS framework 0.1.0"`）。
4. 執行 `.\package-framework.ps1`，確認輸出名為 `dist\Codelk-VS-framework-<版本>.zip`，且 zip 內 `framework.json` 的 `sourceCommit` 與 `sourceDirty: false` 正確。

`package-framework.ps1` 不會自動遞增 `VERSION` 或打 tag——這兩步是發版者（人或 agent）的責任，依上述清單執行。commit message 一律依 `AGENTS.md` 規則，不得含任何 AI 工具署名或共同作者標記。

**不會**打包：`.env`、`start-*.ps1`（含真實金鑰）、`.claude/` 的實際設定與快取、`.codex/` 的 `*.sqlite`／`.sandbox/`／`skills/` 等執行期資料。腳本內建防呆，若暫存目錄混入上述檔案會直接中止。

常用參數：

```powershell
.\package-framework.ps1 -OutFile my.zip    # 自訂輸出路徑
.\package-framework.ps1 -KeepFolder        # 保留暫存資料夾方便檢查
```
