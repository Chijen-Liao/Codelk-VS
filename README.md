# Codelk-VS：多 AI 代理專案隔離開發環境範本

Codelk-VS 是一套專為 **Windows 與 VS Code** 設計的多 AI 代理設定框架，將 **Claude Code**、**OpenAI Codex** 與 **Gemini CLI** 的設定、金鑰、對話紀錄與快取資料庫完全隔離在單一專案目錄內，不污染系統全域環境，並支援自訂第三方 API 中轉站。

專案同時提供兩種使用模式：

* **專案隔離模式**：所有設定與執行期資料鎖定在專案資料夾內，以 `start-*.ps1` 啟動。
* **全域使用者模式**：以 `install-global.ps1` 將同一份設定套用到目前 Windows 使用者的家目錄，讓任何資料夾都能直接使用。

---

## 核心特性

* **零全域污染**：專案隔離模式無需修改 Windows 系統環境變數（`setx`），所有設定與快取均鎖定於專案資料夾內。
* **多模型中轉支援**：三套工具皆支援接入自訂 API Gateway（如 `yundu.lol`）。
* **集中設定**：端點與金鑰集中在 `privacy-settings.conf`，由腳本套用到各工具設定檔。
* **`/model` 清單同步**：`sync-models.ps1` 可手寫或自動向各工具自己的中轉站抓取模型清單，補齊 Claude／Codex／Gemini 的 `/model` 選單。
* **關閉工具署名**：預設關閉 Claude Code 的 `Co-Authored-By`／session URL 標記，並以指示檔禁止 Claude／Codex／Gemini 在 commit 或 PR 加入任何工具署名。
* **Git 安全隔離**：內建完整的 `.gitignore` 規則，自動排除所有明文金鑰、本地腳本與 `.sqlite` 狀態資料庫，僅保留 `templates/` 下的 `.example` 範本。
* **可還原的全域安裝**：`install-global.ps1` 會備份既有檔案並記錄 manifest，可用 `-Uninstall` 還原。
* **VS Code 深度整合**：提供一鍵喚起腳本，同時讓側邊欄擴充套件與內建終端機繼承專案隔離環境。

---

## 設計原則

* **範本一律放 `templates/`，正式檔一律由 `apply-settings.ps1` 產出且不進版控**（唯一例外是 `templates/` 本身）。
* `templates/` 目錄結構鏡像目標路徑：`templates/<相對路徑>.example` → `<相對路徑>`。
* 既有正式檔不會被範本覆蓋，腳本只更新由 `privacy-settings.conf` 驅動的欄位，重複執行具冪等性。
* **單一治理來源**：完整規則只放根目錄 `AGENTS.md`；根目錄 `CLAUDE.md`、`GEMINI.md` 只是指向它的薄包覆（`@AGENTS.md`），各工具目錄不另放副本，避免之後開發時多份規則各自漂移。
* 所有 PowerShell 腳本維持 ASCII-only（Windows PowerShell 5.1 對無 BOM 的 UTF-8 中文會誤讀）。

---

## 專案結構（概覽）

```text
Codelk-VS/
├── README.md              # 專案說明（本文件）
├── docs/                  # 使用手冊與架構文件
├── templates/             # 唯一進版控的範本集中地（鏡像目標路徑）
├── apply-settings.ps1     # 產出範本 + 套用 privacy-settings.conf
├── sync-models.ps1        # 同步三個 CLI 的 /model 清單
├── install-global.ps1     # 全域使用者設定安裝／還原
├── package-framework.ps1  # 框架打包腳本
├── VERSION                # 框架版本（語意化版本，唯一來源）
├── .gitignore             # Git 安全排除規則
├── .codelk/               # 未來主要項目資料夾骨架（目前僅 .gitkeep）
└── .claude/ .codex/ .gemini/ .env start-*.ps1 privacy-settings.conf  # [已忽略] 執行期產出
```

完整檔案樹與各檔案用途請見 [docs/architecture.md](docs/architecture.md)。

---

## 文件

| 文件 | 內容 |
|---|---|
| [docs/usage.md](docs/usage.md) | 使用手冊：前置需求、一鍵初始化、啟動方式、設定套用、`/model` 清單、關閉署名、全域安裝、打包 |
| [docs/architecture.md](docs/architecture.md) | 專案檔案架構、範本對應表與設計原則 |

---

## 快速開始（摘要）

```powershell
# 1. 安裝 CLI 工具（詳見使用手冊）
irm https://claude.ai | iex
npm install -g @openai/codex @google/gemini-cli

# 2. 產生正式設定檔（第一次執行會建立 privacy-settings.conf）
.\apply-settings.ps1

# 3. 填入 privacy-settings.conf 的端點與金鑰後再次套用
.\apply-settings.ps1

# 4. 啟動隔離的 VS Code 開發環境
.\start-vs-code.ps1
```

完整步驟、參數與注意事項請見 [docs/usage.md](docs/usage.md)。

---

## 支援工具

| 工具 | 設定位置（專案隔離模式） | 全域位置（`install-global.ps1`） |
|---|---|---|
| Claude Code | `.claude/settings.json` | `%USERPROFILE%\.claude\settings.json` |
| OpenAI Codex | `.codex/config.toml`、`.codex/models.codelk.json` | `%USERPROFILE%\.codex\config.toml`、`models.codelk.json` |
| Gemini CLI | `.gemini/settings.json`、`.env` | `%USERPROFILE%\.gemini\settings.json`、`.gemini\.env` |
