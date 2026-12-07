from __future__ import annotations

import logging
import re
import shutil
import subprocess
import sys
import tempfile
import time
import uuid
from pathlib import Path
from typing import Any, Literal
from urllib.parse import quote

import httpx
import yt_dlp
from fastapi import BackgroundTasks, FastAPI, HTTPException, Query, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, StreamingResponse
from pydantic import BaseModel, Field

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(message)s",
)
logger = logging.getLogger("idarat.extractor")

app = FastAPI(
    title="Idarat Al-Malafat Media Extractor Engine",
    description="Watermark-free media extraction engine powered by FastAPI + yt-dlp for the Native iOS File Manager app.",
    version="1.1.0",
)

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

TEMP_DOWNLOAD_DIR = Path(tempfile.gettempdir()) / "idarat_almalafat_cache"
TEMP_DOWNLOAD_DIR.mkdir(parents=True, exist_ok=True)

# Short-lived in-memory stream session cache so cookie/IP-bound CDNs (like TikTok)
# stream immediately at LAN speed without re-running yt-dlp JS challenge twice.
STREAM_CACHE: dict[str, dict[str, Any]] = {}
STREAM_CACHE_TTL_SEC = 1800


def resolve_ffmpeg_path() -> str | None:
    system_ffmpeg = shutil.which("ffmpeg")
    if system_ffmpeg:
        return system_ffmpeg
    try:
        import imageio_ffmpeg

        exe = imageio_ffmpeg.get_ffmpeg_exe()
        if exe and Path(exe).exists():
            return exe
    except Exception:
        pass
    return None


def prune_stream_cache() -> None:
    now = time.time()
    expired = [k for k, v in STREAM_CACHE.items() if now - v.get("created_at", 0) > STREAM_CACHE_TTL_SEC]
    for k in expired:
        STREAM_CACHE.pop(k, None)


class ExtractRequest(BaseModel):
    url: str = Field(..., description="Target video/audio page URL or direct media link")
    media_type: Literal["video", "audio"] = Field(
        default="video", description="Desired output mode: video (MP4) or audio (M4A/MP3)"
    )
    audio_format: Literal["m4a", "mp3"] = Field(
        default="m4a", description="Preferred audio container when media_type is audio"
    )
    preferred_quality: str = Field(
        default="best", description="Preferred video height such as best, 2160, 1080, 720, 480"
    )


class FormatOption(BaseModel):
    format_id: str
    ext: str
    resolution: str
    filesize: int | None = None
    vcodec: str | None = None
    acodec: str | None = None
    watermark_free: bool = True
    is_audio_only: bool = False
    direct_url: str | None = None


class ExtractResponse(BaseModel):
    success: bool = True
    title: str
    sanitized_filename: str
    uploader: str | None = None
    platform: str
    duration: float | None = None
    thumbnail: str | None = None
    resolution: str
    ext: str
    filesize: int | None = None
    watermark_free: bool = True
    direct_url: str
    raw_cdn_url: str | None = None
    server_stream_url: str
    http_headers: dict[str, str] = Field(default_factory=dict)
    formats: list[FormatOption] = Field(default_factory=list)


def sanitize_filename(name: str, max_length: int = 90) -> str:
    cleaned = re.sub(r'[\\/*?:"<>|\r\n\t]+', " ", name).strip()
    cleaned = re.sub(r"\s+", " ", cleaned)
    if not cleaned:
        cleaned = f"media_{uuid.uuid4().hex[:8]}"
    return cleaned[:max_length].strip()


def detect_platform(url: str, extractor: str | None = None) -> str:
    lower_url = url.lower()
    ext_name = (extractor or "").lower()
    if "tiktok" in lower_url or "tiktok" in ext_name:
        return "TikTok"
    if "instagram" in lower_url or "instagram" in ext_name:
        return "Instagram"
    if any(x in lower_url for x in ("twitter.com", "x.com", "t.co")) or "twitter" in ext_name:
        return "X (Twitter)"
    if any(x in lower_url for x in ("youtube.com", "youtu.be")) or "youtube" in ext_name:
        return "YouTube"
    return extractor or "Direct"


def is_watermarked_format(fmt: dict[str, Any]) -> bool:
    fid = str(fmt.get("format_id") or "").lower()
    fnote = str(fmt.get("format_note") or "").lower()
    if "watermark" in fid or "watermarked" in fnote:
        return True
    if fid.startswith("download") and "watermark" in fnote:
        return True
    return False


def is_ios_compatible_video(fmt: dict[str, Any]) -> bool:
    ext = (fmt.get("ext") or "").lower()
    vcodec = (fmt.get("vcodec") or "").lower()
    protocol = (fmt.get("protocol") or "").lower()
    if vcodec in ("none", ""):
        return False
    if "m3u8" in protocol or "dash" in protocol:
        return False
    if ext not in ("mp4", "mov", "m4v"):
        return False
    if any(vcodec.startswith(prefix) for prefix in ("avc", "h264", "hvc", "hev", "mp4v")):
        return True
    if vcodec in ("unknown", "h265"):
        return True
    return ext == "mp4" and not any(vcodec.startswith(bad) for bad in ("vp09", "vp9", "av01"))


def is_progressive_with_audio(fmt: dict[str, Any]) -> bool:
    acodec = (fmt.get("acodec") or "").lower()
    vcodec = (fmt.get("vcodec") or "").lower()
    return vcodec != "none" and acodec != "none"


def select_best_format(
    info: dict[str, Any],
    media_type: Literal["video", "audio"],
    preferred_quality: str = "best",
) -> tuple[dict[str, Any], list[FormatOption]]:
    raw_formats: list[dict[str, Any]] = info.get("formats") or []
    if not raw_formats and info.get("url"):
        raw_formats = [info]

    parsed_options: list[FormatOption] = []
    for f in raw_formats:
        f_url = f.get("url")
        if not f_url:
            continue
        wm = is_watermarked_format(f)
        vcodec = f.get("vcodec")
        acodec = f.get("acodec")
        is_audio = (vcodec in (None, "none")) and (acodec not in (None, "none"))
        width = f.get("width")
        height = f.get("height")
        res = f"{width}x{height}" if (width and height) else (f.get("resolution") or ("Audio" if is_audio else "HD"))
        size = f.get("filesize") or f.get("filesize_approx")
        parsed_options.append(
            FormatOption(
                format_id=str(f.get("format_id") or "default"),
                ext=str(f.get("ext") or ("m4a" if is_audio else "mp4")),
                resolution=res,
                filesize=int(size) if isinstance(size, (int, float)) else None,
                vcodec=vcodec,
                acodec=acodec,
                watermark_free=not wm,
                is_audio_only=is_audio,
                direct_url=f_url,
            )
        )

    max_height: int | None = None
    if preferred_quality.isdigit():
        max_height = int(preferred_quality)

    if media_type == "audio":
        audio_candidates = [
            f
            for f in raw_formats
            if f.get("url")
            and (f.get("vcodec") in (None, "none"))
            and (f.get("acodec") not in (None, "none"))
            and "m3u8" not in str(f.get("protocol") or "")
        ]
        audio_candidates.sort(
            key=lambda f: (
                1 if str(f.get("ext") or "").lower() in ("m4a", "mp3", "aac") else 0,
                float(f.get("abr") or f.get("tbr") or 0),
                int(f.get("filesize") or f.get("filesize_approx") or 0),
            ),
            reverse=True,
        )
        if audio_candidates:
            return audio_candidates[0], parsed_options

    progressive_candidates = [
        f
        for f in raw_formats
        if f.get("url") and is_progressive_with_audio(f)
    ]

    def video_sort_key(f: dict[str, Any]) -> tuple[Any, ...]:
        wm_free = 0 if is_watermarked_format(f) else 1
        ios_ok = 1 if is_ios_compatible_video(f) else 0
        vcodec_str = str(f.get("vcodec") or "").lower()
        h264_pref = 1 if vcodec_str.startswith(("avc", "h264")) else 0
        height = int(f.get("height") or 0)
        within_cap = 1 if (max_height is None or height <= max_height or height == 0) else 0
        tbr = float(f.get("tbr") or 0)
        size = int(f.get("filesize") or f.get("filesize_approx") or 0)
        return (wm_free, within_cap, ios_ok, height, h264_pref, tbr, size)

    if progressive_candidates:
        progressive_candidates.sort(key=video_sort_key, reverse=True)
        return progressive_candidates[0], parsed_options

    any_url_formats = [f for f in raw_formats if f.get("url")]
    if any_url_formats:
        any_url_formats.sort(key=video_sort_key, reverse=True)
        return any_url_formats[0], parsed_options

    if info.get("url"):
        return info, parsed_options

    raise HTTPException(status_code=422, detail="لم يتم العثور على رابط وسائط مباشر صالح لهذا المقطع.")


def build_ydl_opts() -> dict[str, Any]:
    opts: dict[str, Any] = {
        "quiet": True,
        "no_warnings": True,
        "noplaylist": True,
        "geo_bypass": True,
        "nocheckcertificate": False,
        "extract_flat": False,
        "extractor_args": {
            "youtube": {"player_client": ["ios", "web"]},
        },
    }
    ffmpeg_exe = resolve_ffmpeg_path()
    if ffmpeg_exe:
        opts["ffmpeg_location"] = ffmpeg_exe
    return opts


def extract_cookie_header(ydl: yt_dlp.YoutubeDL) -> str | None:
    try:
        cookies = [f"{c.name}={c.value}" for c in ydl.cookiejar]
        return "; ".join(cookies) if cookies else None
    except Exception:
        return None


@app.get("/api/health")
def health_check() -> dict[str, Any]:
    ffmpeg_path = resolve_ffmpeg_path()
    return {
        "status": "ok",
        "service": "Idarat Al-Malafat Media Extractor",
        "yt_dlp_version": yt_dlp.version.__version__,
        "python_version": sys.version.split()[0],
        "ffmpeg_installed": ffmpeg_path is not None,
    }


@app.post("/api/update-ytdlp")
def update_ytdlp() -> dict[str, Any]:
    old_version = yt_dlp.version.__version__
    try:
        proc = subprocess.run(
            [sys.executable, "-m", "pip", "install", "--upgrade", "yt-dlp"],
            capture_output=True,
            text=True,
            timeout=120,
            check=False,
        )
        ver_proc = subprocess.run(
            [sys.executable, "-c", "import yt_dlp; print(yt_dlp.version.__version__)"],
            capture_output=True,
            text=True,
            timeout=15,
            check=False,
        )
        new_version = ver_proc.stdout.strip() or old_version
        return {
            "success": proc.returncode == 0,
            "old_version": old_version,
            "new_version": new_version,
            "updated": old_version != new_version,
            "message": f"تم التحقق من التحديث بنجاح ({new_version})" if proc.returncode == 0 else proc.stderr.strip(),
        }
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"تعذر تحديث yt-dlp: {exc}") from exc


@app.post("/api/extract", response_model=ExtractResponse)
def extract_media(payload: ExtractRequest, request: Request) -> ExtractResponse:
    target_url = payload.url.strip()
    logger.info("Extract request from %s for URL: %s (type=%s)", request.client.host if request.client else "client", target_url, payload.media_type)
    if not target_url.startswith(("http://", "https://")):
        raise HTTPException(status_code=400, detail="يرجى إدخال رابط صالح يبدأ بـ http أو https.")

    prune_stream_cache()
    ydl_opts = build_ydl_opts()
    try:
        with yt_dlp.YoutubeDL(ydl_opts) as ydl:
            info = ydl.extract_info(target_url, download=False)
            if not info:
                raise HTTPException(status_code=404, detail="تعذر استخراج بيانات المقطع.")
            if "entries" in info and info["entries"]:
                info = next((e for e in info["entries"] if e), None)
                if not info:
                    raise HTTPException(status_code=404, detail="القائمة فارغة أو لا تحتوي على مقاطع متاحة.")

            chosen_fmt, all_options = select_best_format(
                info=info,
                media_type=payload.media_type,
                preferred_quality=payload.preferred_quality,
            )

            raw_headers: dict[str, Any] = {}
            raw_headers.update(info.get("http_headers") or {})
            raw_headers.update(chosen_fmt.get("http_headers") or {})
            headers = {str(k): str(v) for k, v in raw_headers.items() if v}

            cookie_header = extract_cookie_header(ydl)
            if cookie_header and "Cookie" not in headers:
                headers["Cookie"] = cookie_header

    except yt_dlp.utils.DownloadError as exc:
        logger.warning("yt-dlp DownloadError for %s: %s", target_url, exc)
        raise HTTPException(status_code=422, detail=f"تعذر استخراج المقطع: {exc}") from exc
    except HTTPException:
        raise
    except Exception as exc:
        logger.exception("Unexpected extraction error for %s", target_url)
        raise HTTPException(status_code=500, detail=f"خطأ داخلي أثناء الاستخراج: {exc}") from exc

    title = str(info.get("title") or "مقطع بدون عنوان").strip()
    clean_name = sanitize_filename(title)
    platform = detect_platform(target_url, info.get("extractor_key") or info.get("extractor"))

    if payload.media_type == "audio":
        ext = str(chosen_fmt.get("ext") or payload.audio_format).lower()
        if ext not in ("m4a", "mp3", "aac", "opus", "webm"):
            ext = payload.audio_format
        resolution = "صوت فقط (Audio)"
    else:
        ext = str(chosen_fmt.get("ext") or "mp4").lower()
        w, h = chosen_fmt.get("width"), chosen_fmt.get("height")
        resolution = f"{w}x{h}" if (w and h) else str(chosen_fmt.get("resolution") or "HD")

    filesize_raw = chosen_fmt.get("filesize") or chosen_fmt.get("filesize_approx") or info.get("filesize")
    filesize = int(filesize_raw) if isinstance(filesize_raw, (int, float)) else None
    wm_free = not is_watermarked_format(chosen_fmt)

    raw_cdn_url = str(chosen_fmt["url"])
    base_url = str(request.base_url).rstrip("/")

    # Register fast zero-reextraction proxy stream token
    stream_token = uuid.uuid4().hex
    STREAM_CACHE[stream_token] = {
        "url": raw_cdn_url,
        "headers": headers,
        "filename": f"{clean_name}.{ext}",
        "ext": ext,
        "filesize": filesize,
        "created_at": time.time(),
    }
    proxy_stream_url = f"{base_url}/api/proxy-stream/{stream_token}"

    stream_params = (
        f"url={quote(target_url, safe='')}"
        f"&media_type={payload.media_type}"
        f"&audio_format={payload.audio_format}"
        f"&quality={quote(payload.preferred_quality, safe='')}"
    )
    server_stream_url = f"{base_url}/api/server-download?{stream_params}"

    # When a platform binds CDN URLs to extractor session cookies/IP (e.g., TikTok tt_chain_token),
    # serve primary `direct_url` through our instant LAN proxy stream to prevent HTTP 403 on iOS!
    needs_session_proxy = ("Cookie" in headers) or (platform == "TikTok")
    primary_download_url = proxy_stream_url if needs_session_proxy else raw_cdn_url
    client_headers = {} if needs_session_proxy else headers

    logger.info(
        "Extracted '%s' [%s] res=%s size=%s proxy=%s",
        clean_name[:40],
        platform,
        resolution,
        filesize,
        needs_session_proxy,
    )

    return ExtractResponse(
        success=True,
        title=title,
        sanitized_filename=f"{clean_name}.{ext}",
        uploader=info.get("uploader") or info.get("channel"),
        platform=platform,
        duration=float(info["duration"]) if isinstance(info.get("duration"), (int, float)) else None,
        thumbnail=info.get("thumbnail"),
        resolution=resolution,
        ext=ext,
        filesize=filesize,
        watermark_free=wm_free,
        direct_url=primary_download_url,
        raw_cdn_url=raw_cdn_url,
        server_stream_url=server_stream_url,
        http_headers=client_headers,
        formats=all_options[:15],
    )


@app.get("/api/proxy-stream/{token}")
async def proxy_stream(token: str) -> StreamingResponse:
    entry = STREAM_CACHE.get(token)
    if not entry:
        raise HTTPException(status_code=404, detail="انتهت صلاحية رابط البث المؤقت، أعد المحاولة.")

    target_url = entry["url"]
    headers = dict(entry.get("headers") or {})
    ext = entry.get("ext", "mp4")
    media_mime = "audio/mp4" if ext == "m4a" else ("audio/mpeg" if ext == "mp3" else "video/mp4")

    client = httpx.AsyncClient(follow_redirects=True, timeout=60.0)
    req = client.build_request("GET", target_url, headers=headers)
    upstream = await client.send(req, stream=True)

    if upstream.status_code >= 400:
        await upstream.aclose()
        await client.aclose()
        raise HTTPException(status_code=upstream.status_code, detail=f"رفض خادم المنصة البث (HTTP {upstream.status_code})")

    resp_headers: dict[str, str] = {}
    if "content-length" in upstream.headers:
        resp_headers["Content-Length"] = upstream.headers["content-length"]
    elif entry.get("filesize"):
        resp_headers["Content-Length"] = str(entry["filesize"])

    safe_ascii_name = f"media.{ext}"
    encoded_utf8 = quote(entry["filename"])
    resp_headers["Content-Disposition"] = f"attachment; filename=\"{safe_ascii_name}\"; filename*=UTF-8''{encoded_utf8}"

    async def byte_iterator():
        try:
            async for chunk in upstream.aiter_bytes(chunk_size=65536):
                yield chunk
        finally:
            await upstream.aclose()
            await client.aclose()

    return StreamingResponse(byte_iterator(), media_type=media_mime, headers=resp_headers)


def _cleanup_file(path: Path) -> None:
    try:
        if path.exists():
            path.unlink()
    except OSError:
        pass


@app.get("/api/server-download")
def server_download(
    background_tasks: BackgroundTasks,
    url: str = Query(..., description="Original media URL"),
    media_type: Literal["video", "audio"] = Query(default="video"),
    audio_format: Literal["m4a", "mp3"] = Query(default="m4a"),
    quality: str = Query(default="best"),
) -> FileResponse:
    job_id = uuid.uuid4().hex[:12]
    outtmpl = str(TEMP_DOWNLOAD_DIR / f"{job_id}.%(ext)s")
    ffmpeg_exe = resolve_ffmpeg_path()
    has_ffmpeg = ffmpeg_exe is not None

    ydl_opts = build_ydl_opts()
    ydl_opts["outtmpl"] = outtmpl

    if media_type == "audio":
        if has_ffmpeg:
            ydl_opts["format"] = "bestaudio/best"
            ydl_opts["postprocessors"] = [
                {
                    "key": "FFmpegExtractAudio",
                    "preferredcodec": audio_format,
                    "preferredquality": "192",
                }
            ]
        else:
            ydl_opts["format"] = "bestaudio[ext=m4a]/bestaudio[ext=mp3]/bestaudio/best"
    else:
        height_filter = f"[height<={int(quality)}]" if quality.isdigit() else ""
        if has_ffmpeg:
            ydl_opts["format"] = (
                f"bestvideo[ext=mp4][vcodec^=avc1]{height_filter}+bestaudio[ext=m4a]/"
                f"best[ext=mp4]{height_filter}/best{height_filter}"
            )
            ydl_opts["merge_output_format"] = "mp4"
        else:
            ydl_opts["format"] = f"best[ext=mp4]{height_filter}/best{height_filter}"

    try:
        with yt_dlp.YoutubeDL(ydl_opts) as ydl:
            info = ydl.extract_info(url, download=True)
            if "entries" in info and info["entries"]:
                info = info["entries"][0]
            title = sanitize_filename(str(info.get("title") or "video"))
    except Exception as exc:
        raise HTTPException(status_code=422, detail=f"فشل التحميل عبر الخادم: {exc}") from exc

    matches = list(TEMP_DOWNLOAD_DIR.glob(f"{job_id}.*"))
    if not matches:
        raise HTTPException(status_code=500, detail="لم يتم إيجاد الملف المستخرج على الخادم.")

    downloaded_path = matches[0]
    ext = downloaded_path.suffix.lstrip(".") or ("m4a" if media_type == "audio" else "mp4")
    media_mime = "audio/mp4" if ext == "m4a" else ("audio/mpeg" if ext == "mp3" else "video/mp4")

    background_tasks.add_task(_cleanup_file, downloaded_path)
    return FileResponse(
        path=str(downloaded_path),
        media_type=media_mime,
        filename=f"{title}.{ext}",
    )


if __name__ == "__main__":
    import uvicorn

    uvicorn.run("main:app", host="0.0.0.0", port=8090)
