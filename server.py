# Jack Ke 2026/06 ; FastAPI server for streaming ASR
# Receive audio chunks from middle(handle.php), convert to WAV by using **FFmpeg** tool,
# calling underlying Llama-server for inference, return text in **Traditional Chinese** to frontend.
#

from fastapi import FastAPI, UploadFile, File, Form
from opencc import OpenCC
import requests
import os
import shutil
import subprocess
import asyncio

app = FastAPI()
cc = OpenCC('s2t')     # convert to Traditional Chinese
LLAMA_URL = "http://127.0.0.1:8080/v1/audio/transcriptions"
HTTP_SESSION = requests.Session()

SAMPLE_RATE = 16000
CHANNELS = 1
MAX_STREAM_BYTES = 100 * 1024 * 1024
STREAM_WINDOW_SECONDS = int(os.getenv("ASR_STREAM_WINDOW_SECONDS", "8"))
INFER_EVERY_N_CHUNKS = max(1, int(os.getenv("ASR_INFER_EVERY_N_CHUNKS", "2")))
STREAM_TIMEOUT_SECONDS = int(os.getenv("ASR_STREAM_TIMEOUT_SECONDS", "20"))
FINAL_TIMEOUT_SECONDS = int(os.getenv("ASR_FINAL_TIMEOUT_SECONDS", "40"))

# 建立本地串流快取專用主目錄
STREAM_CACHE_DIR = "/tmp/asr_stream_cache"
os.makedirs(STREAM_CACHE_DIR, exist_ok=True)

def _decode_source_to_wav(src_path: str, wav_path: str, max_seconds: int | None) -> None:
    def run_decode(window_seconds: int | None) -> None:
        cmd = [
            "ffmpeg",
            "-hide_banner",
            "-loglevel", "error",
            "-y",
        ]
        if window_seconds is not None:
            cmd += ["-sseof", f"-{window_seconds}"]
        cmd += [
            "-i", src_path,
            "-ar", str(SAMPLE_RATE),
            "-ac", str(CHANNELS),
            wav_path,
        ]
        subprocess.run(cmd, check=True, capture_output=True)

    try:
        run_decode(max_seconds)
    except subprocess.CalledProcessError:
        if max_seconds is None:
            raise
        # Tail decode can fail on short/edge segments; retry full decode.
        run_decode(None)


def _infer_with_llama(wav_path: str, timeout_seconds: int) -> str:
    with open(wav_path, "rb") as f:
        response = HTTP_SESSION.post(
            LLAMA_URL,
            files={"file": f},
            data={
                "language": "zh",
                "response_format": "json"
            },
            timeout=timeout_seconds
        )

    response.raise_for_status()
    result = response.json()
    return result.get("text", "")


def _read_last_text(path: str) -> str:
    if not os.path.exists(path):
        return ""
    with open(path, "r", encoding="utf-8") as f:
        return f.read()


def _write_last_text(path: str, text: str) -> None:
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)

@app.post("/api/transcribe")
async def transcribe(
    file: UploadFile = File(None),
    session_id: str = Form(...),
    chunk_index: int = Form(...),
    is_final: str = Form("0")
):
    # 建立此連線專用的暫存目錄
    session_dir = os.path.join(STREAM_CACHE_DIR, session_id)
    os.makedirs(session_dir, exist_ok=True)

    accumulated_src_path = os.path.join(session_dir, "accumulated.src")
    wav_output_path = os.path.join(session_dir, "infer.wav")
    latest_text_path = os.path.join(session_dir, "latest_text.txt")

    try:
        # 1. 直接累積原始串流切片，避免逐 chunk 解碼失敗
        if file is not None:
            content = await file.read()
            if len(content) > 0:
                with open(accumulated_src_path, "ab") as f:
                    f.write(content)

        # 錄音若總容量突破 MAX_STREAM_BYTES，主動切斷防止硬碟塞爆
        if os.path.exists(accumulated_src_path) and os.path.getsize(accumulated_src_path) > MAX_STREAM_BYTES:
            return {"text": "[錄音檔長度超出限制，系統終止]", "error": "Max stream limit reached"}

        # 若檔案尚未生成（例如前端只丟了一個最後的空終止信號）
        if not os.path.exists(accumulated_src_path) or os.path.getsize(accumulated_src_path) == 0:
            return {"text": ""}

        if is_final != "1" and chunk_index % INFER_EVERY_N_CHUNKS != 0:
            return {"text": _read_last_text(latest_text_path)}

        # 2. 即時模式僅取最近幾秒音訊，final 再做全段推論
        max_seconds = None if is_final == "1" else STREAM_WINDOW_SECONDS
        await asyncio.to_thread(_decode_source_to_wav, accumulated_src_path, wav_output_path, max_seconds)

        text = ""
        # 3. 呼叫底層 Llama-server AI 推論模組
        if os.path.exists(wav_output_path) and os.path.getsize(wav_output_path) > 0:
            timeout = FINAL_TIMEOUT_SECONDS if is_final == "1" else STREAM_TIMEOUT_SECONDS
            try:
                text = await asyncio.to_thread(_infer_with_llama, wav_output_path, timeout)
            except requests.exceptions.Timeout:
                if is_final != "1":
                    return {"text": _read_last_text(latest_text_path)}
                raise
            except requests.exceptions.RequestException:
                if is_final != "1":
                    return {"text": _read_last_text(latest_text_path)}
                raise
            text = text.replace("language Chinese<asr_text>", "")

            # 即時與最終結果都統一輸出繁體中文
            text = cc.convert(text)

            _write_last_text(latest_text_path, text)
            
        # 4. 💡 垃圾自動回收：如果前端表示錄音已點擊結束停止，即刻完整清除此連線之快取檔案
        if is_final == "1":
            if os.path.exists(session_dir):
                shutil.rmtree(session_dir)

        return {"text": text}

    except Exception as e:
        # 發生異常時，仍試圖在最後訊號時清理快取
        if is_final == "1" and os.path.exists(session_dir):
            shutil.rmtree(session_dir)
        return {"text": "", "error": str(e)}