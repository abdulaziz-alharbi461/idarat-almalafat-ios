@echo off
chcp 65001 >nul
title Idarat Al-Malafat - Media Extractor Engine (FastAPI + yt-dlp :8090)
echo ========================================================
echo   محرك استخراج الوسائط - تطبيق إدارة الملفات (iOS)
echo   FastAPI + yt-dlp Watermark-Free Media Extractor (Port 8090)
echo ========================================================
echo.

cd /d "%~dp0"

if not exist ".venv" (
    echo [*] جاري إنشاء البيئة الافتراضية Python Virtual Environment...
    python -m venv .venv
)

call .venv\Scripts\activate.bat

echo [*] جاري التحقق من الحزم وتحديث yt-dlp لأحدث إصدار...
python -m pip install --upgrade pip >nul
python -m pip install -r requirements.txt
python -m pip install --upgrade yt-dlp

echo.
echo [*] عناوين الشبكة المحلية للاتصال من الآيفون (الوضع الهجين):
for /f "tokens=2 delims=:" %%a in ('ipconfig ^| findstr /c:"IPv4"') do (
    echo     http://%%a:8090
)
echo.
echo [*] جاري تشغيل خادم الاستخراج على المنفذ 8090...
python -m uvicorn main:app --host 0.0.0.0 --port 8090
pause
