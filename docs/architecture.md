# Codelk-VS 檔案架構

本文件說明專案的檔案配置、範本對應關係與設計原則。操作步驟請見 [usage.md](usage.md)。

---

## 設計原則

* **範本一律放 `templates/`，正式檔一律由 `apply-settings.ps1` 產出且不進版控**（唯一例外是 `templates/` 本身）。
* `templates/` 目錄結構鏡像目標路徑：`templates/<相對路徑>.example` → `<相對路徑>`。`apply-settings.ps1` 第一次執行時會建立不存在的正式檔，既有檔案不覆蓋。
* 所有 PowerShell 腳本維持 ASCII-only（Windows PowerShell 5.1 對無 BOM 的 UTF-8 中文會誤讀）。
* `.gitignore` 排除所有明文金鑰、本地產出腳本、`privacy-settings.conf`、各工具隔離目錄的執行期資料與 `dist/`；只保留 `templates/**/*.example`。

---

## 專案檔案樹

```text
Codelk-VS/
├── templates/                        # ★ 唯一進版控的範本集中地（鏡像目標路徑）
│   ├── privacy-settings.conf.example # 集中設定範本 → privacy-settings.conf
│   ├── .env.example                  # Gemini 環境變數範本 → .env
│   ├── start-claude.ps1.example      # Claude 專案隔離啟動腳本範本
│   ├── start-codex.ps1.example       # Codex 專案隔離啟動腳本範本
│   ├── start-gemini.ps1.example      # Gemini 專案隔離啟動腳本範本
│   ├── start-vs-code.ps1.example     # VS Code 整合隔離啟動腳本範本
│   ├── .claude/settings.json.example # Claude 設定範本 → .claude/settings.json
│   ├── .codex/config.toml.example    # Codex 模型與中轉站端點範本 → .codex/config.toml
│   ├── .gemini/settings.json.example # Gemini 驗證模式與 IDE 聯動範本 → .gemini/settings.json
│   ├── CLAUDE.md.example             # 禁止工具署名指示範本 → CLAUDE.md
│   ├── AGENTS.md.example             # 禁止工具署名指示範本 → AGENTS.md
│   ├── GEMINI.md.example             # 禁止工具署名指示範本 → GEMINI.md
│   ├── .claude/CLAUDE.md.example     # → .claude/CLAUDE.md
│   ├── .codex/AGENTS.md.example      # → .codex/AGENTS.md
│   └── .gemini/GEMINI.md.example     # → .gemini/GEMINI.md
├── .claude/                          # Claude Code 隔離目錄（僅產出檔，不進 Git）
│   ├── settings.json                 # [已忽略] Claude 實際設定與金鑰（attribution 已關閉）
│   ├── CLAUDE.md                     # [已忽略] 由範本產出（禁止工具署名）
│   ├── settings.json.bak             # [已忽略] 覆寫前備份
│   └── cache/ plugins/ sessions/ ... # [已忽略] 執行期快取
├── .codex/                           # Codex 隔離目錄（僅產出檔，不進 Git）
│   ├── config.toml                   # [已忽略] 由範本產出
│   ├── AGENTS.md                     # [已忽略] 由範本產出（禁止工具署名）
│   ├── models.codelk.json            # [已忽略] 由 sync-models.ps1 產出的 /model 目錄
│   ├── skills/                       # [已忽略、不打包] 系統技能
│   └── *.sqlite / .sandbox/ / tmp/   # [已忽略] 本地記憶、日誌、沙盒與佇列
├── .gemini/
│   ├── settings.json                 # [已忽略] 由範本產出（含 modelConfigs  /model 清單）
│   └── GEMINI.md                     # [已忽略] 由範本產出（禁止工具署名）
├── CLAUDE.md                         # [已忽略] 由範本產出（禁止工具署名）
├── AGENTS.md                         # [已忽略] 由範本產出（禁止工具署名）
├── GEMINI.md                         # [已忽略] 由範本產出（禁止工具署名）
├── .env                              # [已忽略] 由範本產出的 Gemini 實際設定
├── .gitignore                        # Git 安全排除規則
├── README.md                         # 專案說明
├── docs/                             # 使用手冊與架構文件
│   ├── usage.md                      # 使用手冊
│   └── architecture.md               # 本文件
├── package-framework.ps1             # 框架打包腳本（進 Git，亦含於發布 zip）
├── apply-settings.ps1                # 產出範本 + 套用 privacy-settings.conf（進 Git）
├── sync-models.ps1                   # 抓取/寫入三個 CLI 的 /model 清單（進 Git）
├── install-global.ps1                # 依 privacy-settings.conf 安裝全域使用者設定（進 Git）
├── privacy-settings.conf             # [已忽略] 真實端點與金鑰（集中設定）
├── dist/                             # [已忽略] 打包產物輸出目錄
├── start-claude.ps1                  # [已忽略] 由範本產出，含金鑰
├── start-codex.ps1                   # [已忽略] 由範本產出，含金鑰
├── start-gemini.ps1                  # [已忽略] 由範本產出
└── start-vs-code.ps1                 # [已忽略] 由範本產出，含金鑰
```

---

## 範本對應表

| 範本（`templates/`） | 產出檔案 | 說明 |
|---|---|---|
| `privacy-settings.conf.example` | `privacy-settings.conf` | 集中設定（端點、金鑰、模型、`#Models`） |
| `.env.example` | `.env` | Gemini 環境變數 |
| `start-claude.ps1.example` | `start-claude.ps1` | 設定 `CLAUDE_CONFIG_DIR=.claude` 後啟動 `claude` |
| `start-codex.ps1.example` | `start-codex.ps1` | 設定 `CODEX_HOME=.codex` 與 `CODELK_API_KEY` 後啟動 `codex` |
| `start-gemini.ps1.example` | `start-gemini.ps1` | 設定 `GEMINI_CLI_HOME` 後啟動 `gemini` |
| `start-vs-code.ps1.example` | `start-vs-code.ps1` | 繼承隔離環境變數（`CODEX_HOME`、`CODELK_API_KEY`、`CLAUDE_CONFIG_DIR`、`GEMINI_CLI_HOME`）啟動 VS Code（`CreateProcessW` + `DETACHED_PROCESS` + `FreeConsole()`） |
| `.claude/settings.json.example` | `.claude/settings.json` | Claude 端點、金鑰、模型、`attribution`（關閉署名） |
| `.codex/config.toml.example` | `.codex/config.toml` | Codex 模型、`[model_providers.codelk]`、`[features]` 等 |
| `.gemini/settings.json.example` | `.gemini/settings.json` | Gemini 驗證模式與 IDE 聯動 |
| `CLAUDE.md.example` | `CLAUDE.md` | 禁止工具署名指示（專案根目錄） |
| `AGENTS.md.example` | `AGENTS.md` | 禁止工具署名指示（專案根目錄，Codex 讀取） |
| `GEMINI.md.example` | `GEMINI.md` | 禁止工具署名指示（專案根目錄，Gemini 讀取） |
| `.claude/CLAUDE.md.example` | `.claude/CLAUDE.md` | 禁止工具署名指示（Claude config 目錄） |
| `.codex/AGENTS.md.example` | `.codex/AGENTS.md` | 禁止工具署名指示（Codex config 目錄） |
| `.gemini/GEMINI.md.example` | `.gemini/GEMINI.md` | 禁止工具署名指示（Gemini config 目錄） |

---

## 腳本職責

| 腳本 | 職責 |
|---|---|
| `apply-settings.ps1` | 專案隔離模式單一入口：產出範本、套用 `privacy-settings.conf`、呼叫 `sync-models.ps1` |
| `sync-models.ps1` | 依 `#Models` 手寫清單或自動查詢各工具中轉站，寫入三個 CLI 的 `/model` 清單設定 |
| `install-global.ps1` | 將同一份 conf 套用到 `%USERPROFILE%` 的全域設定；以 manifest 支援 `-Uninstall` 還原 |
| `package-framework.ps1` | 打包可分享的框架 zip（只含腳本、文件與 `.example` 範本，內建防呆） |
| `start-*.ps1` | 以專案隔離環境變數啟動各 CLI 或 VS Code（由範本產出，不進 Git） |

---

## 資料流

```text
privacy-settings.conf ──► apply-settings.ps1 ──► .claude/settings.json
                                               ├─► .codex/config.toml
                                               ├─► start-codex.ps1 / start-vs-code.ps1
                                               ├─► .env
                                               └─► .gemini/settings.json
                                   │
                                   └─► sync-models.ps1 ──► modelPicker (Claude)
                                                          ├─► .codex/models.codelk.json
                                                          └─► modelConfigs (Gemini)

templates/<rel>.example ──► apply-settings.ps1（僅建立不存在的檔）──► <rel>

privacy-settings.conf ──► install-global.ps1 ──► %USERPROFILE%\.claude / .codex / .gemini
                                                 + User 環境變數 CODELK_API_KEY
```
