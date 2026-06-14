<?php
/* 2026/06 Jack ; ASR gateway
 * Frontend uploads audio chunks, validates and forwards to FastAPI for transcription.
 * Supports chunked uploads with session management. Handles errors gracefully.
 *
 * Expected POST parameters: 
 * - session_id: string, unique identifier for the session
 * - chunk_index: integer, index of the current audio chunk
 * - is_final: string, "1" if this is the final chunk, "0" otherwise
 * - file: uploaded audio file (optional if is_final is "1" and no more audio is expected)
 */

header('Content-Type: application/json; charset=utf-8');

$PY_ASR_URL = 'http://127.0.0.1:8001/api/transcribe';
$MAX_UPLOAD_SIZE = 50 * 1024 * 1024; // 50MB

function respond_json(int $status, array $payload): void {
    http_response_code($status);
    echo json_encode($payload, JSON_UNESCAPED_UNICODE);
    exit;
}

if ($_SERVER['REQUEST_METHOD'] !== 'POST') {
    respond_json(405, [
        'text' => '',
        'error' => 'Method not allowed'
    ]);
}

// 提取參數
$sessionId = $_POST['session_id'] ?? '';
$chunkIndex = $_POST['chunk_index'] ?? '0';
$isFinal = $_POST['is_final'] ?? '0';

if (empty($sessionId)) {
    respond_json(400, [
        'text' => '',
        'error' => '缺少 session_id 參數'
    ]);
}

// 如果是最後一個結束訊號且沒有帶實體檔案，可以直接轉發空訊號
if ($isFinal === '1' && (!isset($_FILES['file']) || $_FILES['file']['error'] === UPLOAD_ERR_NO_FILE)) {
    $ch = curl_init();
    curl_setopt_array($ch, [
        CURLOPT_URL => $PY_ASR_URL,
        CURLOPT_POST => true,
        CURLOPT_POSTFIELDS => [
            'session_id' => $sessionId,
            'chunk_index' => $chunkIndex,
            'is_final' => $isFinal
        ],
        CURLOPT_RETURNTRANSFER => true,
        CURLOPT_CONNECTTIMEOUT => 5,
        CURLOPT_TIMEOUT => 300,
    ]);
    $response = curl_exec($ch);
    $httpCode = (int)curl_getinfo($ch, CURLINFO_HTTP_CODE);
    curl_close($ch);
    http_response_code($httpCode > 0 ? $httpCode : 500);
    echo $response;
    exit;
}

if (!isset($_FILES['file']) || ($_FILES['file']['error'] ?? UPLOAD_ERR_NO_FILE) !== UPLOAD_ERR_OK) {
    respond_json(400, [
        'text' => '',
        'error' => '沒有上傳音頻檔案或上傳失敗'
    ]);
}

$file = $_FILES['file'];
$tmpPath = (string)($file['tmp_name'] ?? '');
$size = (int)($file['size'] ?? 0);
$originalName = (string)($file['name'] ?? 'audio.webm');

if ($size < 0 || $size > $MAX_UPLOAD_SIZE) {
    respond_json(400, [
        'text' => '',
        'error' => '音頻檔案大小不合法（上限 50MB）'
    ]);
}

$finfo = new finfo(FILEINFO_MIME_TYPE);
$mime = $finfo->file($tmpPath) ?: '';
$extension = strtolower((string)pathinfo($originalName, PATHINFO_EXTENSION));

$allowedMimes = [
    'audio/webm', 'audio/wav', 'audio/x-wav', 'audio/mpeg', 'audio/aac',
    'audio/mp4', 'audio/m4a', 'audio/x-m4a', 'audio/ogg', 'audio/flac',
    'audio/x-flac', 'audio/x-aiff', 'audio/amr', 'audio/3gpp', 'audio/3gpp2',
    'audio/opus', 'application/octet-stream'
];

$allowedExtensions = [
    'webm', 'wav', 'mp3', 'm4a', 'mp4', 'ogg', 'opus', 'file',
    'flac', 'aac', 'amr', '3gp', '3g2', 'aif', 'aiff', 'wma', 'bin'
];

$isAudioMime = str_starts_with($mime, 'audio/');
$isAllowedMime = in_array($mime, $allowedMimes, true);
$isAllowedExtension = in_array($extension, $allowedExtensions, true);

if (!$isAudioMime && !$isAllowedMime && !$isAllowedExtension) {
    respond_json(400, [
        'text' => '',
        'error' => '不支援的音頻格式: ' . $mime
    ]);
}

// 轉發給後端 FastAPI
$ch = curl_init();
curl_setopt_array($ch, [
    CURLOPT_URL => $PY_ASR_URL,
    CURLOPT_POST => true,
    CURLOPT_POSTFIELDS => [
        'file' => new CURLFile($tmpPath, $mime ?: 'application/octet-stream', $originalName),
        'session_id' => $sessionId,
        'chunk_index' => $chunkIndex,
        'is_final' => $isFinal
    ],
    CURLOPT_RETURNTRANSFER => true,
    CURLOPT_CONNECTTIMEOUT => 5,
    CURLOPT_TIMEOUT => 300,
]);

$response = curl_exec($ch);
$httpCode = (int)curl_getinfo($ch, CURLINFO_HTTP_CODE);
$curlError = curl_errno($ch) ? curl_error($ch) : null;
curl_close($ch);

if ($curlError !== null) {
    respond_json(502, [
        'text' => '',
        'error' => 'ASR 內部服務連線失敗: ' . $curlError
    ]);
}

if ($response === false || $response === '') {
    respond_json(502, [
        'text' => '',
        'error' => 'ASR 內部服務無回應'
    ]);
}

http_response_code($httpCode > 0 ? $httpCode : 500);
echo $response;