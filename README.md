# web-asr-streaming

這個目錄提供一套「語音即時轉文字」的串流 ASR 示範專案。

## 專案概述

前端在瀏覽器中錄音，音訊會分段上傳到 PHP Gateway，再轉送給 FastAPI 後端進行語音辨識；後端再呼叫本地的 Llama ASR 模型完成推論。

## 主要檔案

- `index.html`
  - 前端頁面
  - 提供麥克風錄音、波形顯示、即時轉錄結果顯示
- `handle.php`
  - PHP 轉接層
  - 接收前端上傳的音訊 chunk，驗證格式與大小，再轉送至 FastAPI
- `server.py`
  - FastAPI 後端
  - 接收音訊片段、使用 FFmpeg 解碼、呼叫 Llama ASR 推論，回傳繁體中文結果
- `run_asr_backend.sh`
  - 啟動腳本
  - 啟動 `llama-server` 與 `uvicorn`，並將日誌輸出到 `logs/`
- `models/`
  - ASR 模型與 mmproj 檔案
- `logs/`
  - 執行日誌資料夾

## 執行流程

1. 確認環境中已安裝：
   - `llama-server`
   - `uvicorn`
   - `ffmpeg`
   - PHP（用於提供 `handle.php`）
2. 進入此資料夾後執行：
   ```bash
   bash run_asr_backend.sh
   ```
3. 使用 PHP 網頁伺服器開啟前端，例如：
   ```bash
   php -S 127.0.0.1:8000
   ```
4. 在瀏覽器打開：
   ```text
   http://127.0.0.1:8000/index.html
   ```

## 注意事項

- 此專案是「串流」版本，會將音訊切成多個 chunk 送往後端。
- 轉錄結果會轉成繁體中文。
- 若要調整串流窗口與推論頻率，可修改 `run_asr_backend.sh` 中的環境變數。

## 目前使用的推論流程

```text
Cloudflare (前端/SSL) -> index.html
                      -> handle.php
                      -> FastAPI (server.py)
                      -> llama-server (ASR 模型)
```

## 實際運行畫面

下面為實際在瀏覽器與後端運行時的截圖：

<img src="demo/624138.jpg" alt="實際運行畫面" style="width:50%;">
