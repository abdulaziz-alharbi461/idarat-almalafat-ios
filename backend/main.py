from __future__ import annotations

import html as html_lib
import json
import logging
import mimetypes
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import uuid
from pathlib import Path
from typing import Any, Literal
from urllib.parse import quote, unquote, urlparse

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

BACKEND_DIR = Path(__file__).resolve().parent
LOCAL_BIN_DIR = BACKEND_DIR / "bin"

MediaKind = Literal["video", "image", "audio", "document"]


def ensure_ffmpeg_in_path() -> str | None:
    """Ensures `ffmpeg` is available on PATH, staging from `imageio_ffmpeg` into `backend/bin/` if needed."""
    if str(LOCAL_BIN_DIR) not in os.environ.get("PATH", ""):
        os.environ["PATH"] = f"{LOCAL_BIN_DIR}{os.pathsep}" + os.environ.get("PATH", "")

    existing = shutil.which("ffmpeg")
    if existing:
        return existing

    try:
        import imageio_ffmpeg

        src_exe = imageio_ffmpeg.get_ffmpeg_exe()
        if src_exe and Path(src_exe).exists():
            LOCAL_BIN_DIR.mkdir(parents=True, exist_ok=True)
            target_name = "ffmpeg.exe" if os.name == "nt" else "ffmpeg"
            dst_exe = LOCAL_BIN_DIR / target_name
            if not dst_exe.exists():
                shutil.copy2(src_exe, dst_exe)
            if os.name != "nt":
                dst_exe.chmod(0o755)
            return str(dst_exe)
    except Exception as exc:
        logger.warning("Could not stage bundled ffmpeg: %s", exc)
    return None


FFMPEG_EXE = ensure_ffmpeg_in_path()

app = FastAPI(
    title="Idarat Al-Malafat Universal Media & File Extractor",
    description="Universal multi-platform & direct-file extractor powered by FastAPI + yt-dlp + FFmpeg (H.264/AAC iOS Photos ready).",
    version="1.2.0",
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

STREAM_CACHE: dict[str, dict[str, Any]] = {}
STREAM_CACHE_TTL_SEC = 1800

VIDEO_EXTS = {"mp4", "mov", "m4v", "webm", "mkv", "avi", "flv", "ts"}
IMAGE_EXTS = {"jpg", "jpeg", "png", "heic", "heif", "webp", "gif", "bmp"}
AUDIO_EXTS = {"mp3", "m4a", "aac", "wav", "flac", "ogg", "opus"}
DIRECT_FILE_EXTS = VIDEO_EXTS | IMAGE_EXTS | AUDIO_EXTS | {
    "pdf", "zip", "rar", "7z", "tar", "gz", "ipa",
    "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "csv", "json", "epub"
}

KNOWN_YTDLP_DOMAINS = (
    "youtube.com", "youtu.be",
    "tiktok.com",
    "instagram.com",
    "twitter.com", "x.com", "t.co",
    "facebook.com", "fb.watch", "fb.com",
    "snapchat.com",
    "pinterest.com", "pin.it",
    "reddit.com", "redd.it",
    "vimeo.com", "dailymotion.com", "twitch.tv", "soundcloud.com", "bilibili.com",
)


def classify_media_kind(ext: str, mime_type: str = "") -> MediaKind:
    e = ext.lower().lstrip(".")
    m = mime_type.lower()
    if e in VIDEO_EXTS or m.startswith("video/"):
        return "video"
    if e in IMAGE_EXTS or m.startswith("image/"):
        return "image"
    if e in AUDIO_EXTS or m.startswith("audio/"):
        return "audio"
    return "document"


def infer_ext_from_mime_or_url(url: str, mime_type: str = "", fallback: str = "bin") -> str:
    parsed_path = unquote(urlparse(url).path)
    raw_ext = Path(parsed_path).suffix.lower().lstrip(".")
    if raw_ext in DIRECT_FILE_EXTS:
        return "jpg" if raw_ext == "jpeg" else raw_ext

    m = mime_type.split(";")[0].strip().lower()
    mime_map = {
        "video/mp4": "mp4",
        "video/quicktime": "mov",
        "image/jpeg": "jpg",
        "image/jpg": "jpg",
        "image/png": "png",
        "image/webp": "webp",
        "image/gif": "gif",
        "image/heic": "heic",
        "audio/mpeg": "mp3",
        "audio/mp3": "mp3",
        "audio/mp4": "m4a",
        "audio/x-m4a": "m4a",
        "audio/aac": "aac",
        "audio/wav": "wav",
        "application/pdf": "pdf",
        "application/zip": "zip",
        "application/x-zip-compressed": "zip",
        "application/vnd.rar": "rar",
        "application/x-7z-compressed": "7z",
    }
    if m in mime_map:
        return mime_map[m]
    guessed = mimetypes.guess_extension(m) if m else None
    if guessed:
        g = guessed.lstrip(".").lower()
        if g not in ("htm", "html", "jpe"):
            return g
    return fallback


def prune_stream_cache() -> None:
    now = time.time()
    expired = [k for k, v in STREAM_CACHE.items() if now - v.get("created_at", 0) > STREAM_CACHE_TTL_SEC]
    for k in expired:
        STREAM_CACHE.pop(k, None)


def register_proxy_stream(
    raw_url: str,
    headers: dict[str, str],
    filename: str,
    ext: str,
    media_kind: MediaKind,
    base_url: str,
    filesize: int | None = None,
) -> str:
    token = uuid.uuid4().hex
    STREAM_CACHE[token] = {
        "url": raw_url,
        "headers": headers,
        "filename": filename,
        "ext": ext,
        "media_type": media_kind,
        "filesize": filesize,
        "created_at": time.time(),
    }
    return f"{base_url}/api/proxy-stream/{token}"


class ExtractRequest(BaseModel):
    url: str = Field(..., description="Target media page URL or direct file link")
    media_type: Literal["video", "audio", "auto"] = Field(
        default="auto", description="Requested mode: video, audio, or auto-detect"
    )
    audio_format: Literal["m4a", "mp3"] = Field(
        default="m4a", description="Preferred audio format when media_type is audio"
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


class ExtractedMediaItem(BaseModel):
    title: str
    sanitized_filename: str
    media_type: MediaKind
    ext: str
    resolution: str
    filesize: int | None = None
    thumbnail: str | None = None
    direct_url: str
    server_stream_url: str | None = None
    http_headers: dict[str, str] = Field(default_factory=dict)


class ExtractResponse(BaseModel):
    success: bool = True
    title: str
    sanitized_filename: str
    uploader: str | None = None
    platform: str
    media_type: MediaKind = "video"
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
    items: list[ExtractedMediaItem] = Field(default_factory=list)


def sanitize_filename(name: str, max_length: int = 90) -> str:
    cleaned = re.sub(r'[\\/*?:"<>|\r\n\t]+', " ", name).strip()
    cleaned = re.sub(r"\s+", " ", cleaned)
    if not cleaned:
        cleaned = f"media_{uuid.uuid4().hex[:8]}"
    return cleaned[:max_length].strip()


def host_matches_domain(host: str, domain: str) -> bool:
    h = host.lower().strip(".")
    d = domain.lower().strip(".")
    return h == d or h.endswith("." + d)


def detect_platform(url: str, extractor: str | None = None) -> str:
    host = (urlparse(url).hostname or "").lower()
    ext_name = (extractor or "").lower()
    if any(host_matches_domain(host, d) for d in ("tiktok.com",)) or "tiktok" in ext_name:
        return "TikTok"
    if host_matches_domain(host, "instagram.com") or "instagram" in ext_name:
        return "Instagram"
    if any(host_matches_domain(host, d) for d in ("twitter.com", "x.com", "t.co")) or "twitter" in ext_name:
        return "X (Twitter)"
    if any(host_matches_domain(host, d) for d in ("youtube.com", "youtu.be")) or "youtube" in ext_name:
        return "YouTube"
    if any(host_matches_domain(host, d) for d in ("facebook.com", "fb.watch", "fb.com")) or "facebook" in ext_name:
        return "Facebook"
    if host_matches_domain(host, "snapchat.com") or "snapchat" in ext_name:
        return "Snapchat"
    if any(host_matches_domain(host, d) for d in ("pinterest.com", "pin.it")) or host.startswith("pinterest.") or ".pinterest." in host or "pinterest" in ext_name:
        return "Pinterest"
    if extractor and extractor.lower() != "generic":
        return extractor
    return "Direct"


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
    return vcodec not in ("none", "") and acodec not in ("none", "")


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

    max_height: int | None = int(preferred_quality) if preferred_quality.isdigit() else None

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
        if f.get("url")
        and is_progressive_with_audio(f)
        and "m3u8" not in str(f.get("protocol") or "")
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


def should_use_ffmpeg_server_mux(
    info: dict[str, Any],
    chosen_fmt: dict[str, Any],
    requested_mode: Literal["video", "audio"],
    audio_format: str,
    preferred_quality: str,
) -> tuple[bool, str]:
    """
    Returns (needs_server_mux, best_resolution_label).
    Uses server-side FFmpeg muxing/conversion whenever:
      1. Audio-only was requested and raw stream isn't already the requested m4a/mp3 container, OR
      2. A higher-resolution DASH video stream exists (e.g., YouTube 1080p vs 360p progressive), OR
      3. The chosen video stream is HLS/DASH or uses VP9/AV1 that iOS Photos Library would reject.
    """
    if ensure_ffmpeg_in_path() is None:
        w, h = chosen_fmt.get("width"), chosen_fmt.get("height")
        res = f"{w}x{h}" if (w and h) else str(chosen_fmt.get("resolution") or "HD")
        return False, res

    if requested_mode == "audio":
        chosen_ext = str(chosen_fmt.get("ext") or "").lower()
        chosen_vcodec = str(chosen_fmt.get("vcodec") or "none").lower()
        if chosen_ext != audio_format or chosen_vcodec not in ("none", ""):
            return True, f"صوت نقي ({audio_format.upper()})"
        return False, f"صوت ({audio_format.upper()})"

    raw_formats: list[dict[str, Any]] = info.get("formats") or []
    max_cap = int(preferred_quality) if preferred_quality.isdigit() else None

    eligible_heights = []
    for f in raw_formats:
        if f.get("vcodec") in (None, "none") or is_watermarked_format(f):
            continue
        h = int(f.get("height") or 0)
        w = int(f.get("width") or 0)
        if max_cap is not None and h > max_cap:
            continue
        eligible_heights.append((h, w))

    best_h, best_w = max(eligible_heights, default=(0, 0))
    chosen_h = int(chosen_fmt.get("height") or 0)
    chosen_w = int(chosen_fmt.get("width") or 0)

    if not is_progressive_with_audio(chosen_fmt) or not is_ios_compatible_video(chosen_fmt):
        res_label = f"{best_w}x{best_h}" if (best_w and best_h) else "HD (H.264)"
        return True, res_label

    if best_h > chosen_h and best_h >= 720:
        res_label = f"{best_w}x{best_h}" if (best_w and best_h) else f"{best_h}p HD"
        return True, res_label

    res_label = f"{chosen_w}x{chosen_h}" if (chosen_w and chosen_h) else str(chosen_fmt.get("resolution") or "HD")
    return False, res_label


def build_ydl_opts(target_url: str = "") -> dict[str, Any]:
    is_youtube = any(d in target_url.lower() for d in ("youtube.com", "youtu.be"))
    opts: dict[str, Any] = {
        "quiet": True,
        "no_warnings": True,
        # Allow multi-item carousels on Instagram / X / Pinterest while avoiding 500-video YouTube mixes
        "noplaylist": is_youtube,
        "playlistend": 20,
        "geo_bypass": True,
        "nocheckcertificate": False,
        "extract_flat": False,
    }
    ffmpeg_exe = ensure_ffmpeg_in_path()
    if ffmpeg_exe:
        opts["ffmpeg_location"] = ffmpeg_exe
    return opts


def extract_cookie_header(ydl: yt_dlp.YoutubeDL) -> str | None:
    try:
        cookies = [f"{c.name}={c.value}" for c in ydl.cookiejar]
        return "; ".join(cookies) if cookies else None
    except Exception:
        return None


# MARK: - Direct File & Social Image/Carousel Extractors

def try_inspect_direct_file(target_url: str, base_url: str) -> ExtractResponse | None:
    """
    Detects direct file URLs (PDF, ZIP, JPG, PNG, MP4, MP3, etc.) via HTTP headers
    before running yt-dlp if the URL is not a known video platform page, or as a fallback.
    """
    ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15"
    headers = {"User-Agent": ua}
    try:
        with httpx.Client(follow_redirects=True, timeout=12.0) as client:
            resp = client.head(target_url, headers=headers)
            if resp.status_code >= 400 or not resp.headers.get("content-type"):
                req = client.build_request("GET", target_url, headers={**headers, "Range": "bytes=0-1023"})
                resp = client.send(req, stream=True)
                sample = next(resp.iter_bytes(chunk_size=512), b"")
                resp.close()
            else:
                sample = b""

            if resp.status_code >= 400:
                return None

            ctype = resp.headers.get("content-type", "").split(";")[0].strip().lower()
            if "text/html" in ctype or sample.lstrip().lower().startswith((b"<!doctype html", b"<html")):
                return None

            cd = resp.headers.get("content-disposition", "")
            fname_match = re.search(r'filename\*?=(?:UTF-8\'\')?"?([^";]+)"?', cd, flags=re.IGNORECASE)
            raw_name: str
            if fname_match:
                raw_name = unquote(fname_match.group(1))
            else:
                path_part = unquote(urlparse(str(resp.url)).path)
                raw_name = Path(path_part).name or f"file_{uuid.uuid4().hex[:6]}"

            ext = infer_ext_from_mime_or_url(str(resp.url), ctype, fallback="bin")
            if "." in raw_name:
                candidate_ext = Path(raw_name).suffix.lower().lstrip(".")
                if candidate_ext in DIRECT_FILE_EXTS:
                    ext = "jpg" if candidate_ext == "jpeg" else candidate_ext
                stem = Path(raw_name).stem
            else:
                stem = raw_name

            clean_stem = sanitize_filename(stem)
            final_filename = f"{clean_stem}.{ext}"
            media_kind = classify_media_kind(ext, ctype)

            clen = resp.headers.get("content-length")
            # Ignore 1024 ranged content-length when 206 Partial Content was returned
            if resp.status_code == 206 and "content-range" in resp.headers:
                cr_total = resp.headers["content-range"].split("/")[-1]
                filesize = int(cr_total) if cr_total.isdigit() else None
            else:
                filesize = int(clen) if (clen and clen.isdigit()) else None

            proxy_url = register_proxy_stream(
                raw_url=str(resp.url),
                headers=headers,
                filename=final_filename,
                ext=ext,
                media_kind=media_kind,
                base_url=base_url,
                filesize=filesize,
            )

            item = ExtractedMediaItem(
                title=clean_stem,
                sanitized_filename=final_filename,
                media_type=media_kind,
                ext=ext,
                resolution=ext.upper(),
                filesize=filesize,
                thumbnail=str(resp.url) if media_kind == "image" else None,
                direct_url=str(resp.url),
                server_stream_url=proxy_url,
                http_headers=headers,
            )

            return ExtractResponse(
                success=True,
                title=clean_stem,
                sanitized_filename=final_filename,
                platform="Direct",
                media_type=media_kind,
                thumbnail=item.thumbnail,
                resolution=ext.upper(),
                ext=ext,
                filesize=filesize,
                watermark_free=True,
                direct_url=str(resp.url),
                raw_cdn_url=str(resp.url),
                server_stream_url=proxy_url,
                http_headers=headers,
                items=[item],
            )
    except Exception as exc:
        logger.debug("Direct file inspection skipped for %s: %s", target_url, exc)
        return None


def try_extract_x_twitter_api(target_url: str, base_url: str) -> ExtractResponse | None:
    """Extracts X/Twitter single photos, multi-photo/video Carousels, and GIFs via FxTwitter public API."""
    m = re.search(r"(?:twitter\.com|x\.com)/(?:[^/]+)/status/(\d+)", target_url, flags=re.IGNORECASE)
    if not m:
        return None
    tweet_id = m.group(1)
    api_url = f"https://api.fxtwitter.com/status/{tweet_id}"
    try:
        with httpx.Client(follow_redirects=True, timeout=12.0) as client:
            resp = client.get(api_url, headers={"User-Agent": "IdaratAlMalafat/1.2"})
            if resp.status_code != 200:
                return None
            payload = resp.json()
            tweet = payload.get("tweet") or {}
            media_block = tweet.get("media") or {}
            all_media = media_block.get("all") or media_block.get("photos") or []
            if not all_media:
                return None

            author = (tweet.get("author") or {}).get("name") or "X"
            raw_text = (tweet.get("text") or "").strip() or f"X_{tweet_id}"
            base_title = sanitize_filename(raw_text, max_length=70)

            extracted_items: list[ExtractedMediaItem] = []
            for idx, m_obj in enumerate(all_media, start=1):
                m_type = str(m_obj.get("type") or "photo").lower()
                m_url = m_obj.get("url")
                if not m_url:
                    continue
                is_vid = m_type in ("video", "gif")
                kind: MediaKind = "video" if is_vid else "image"
                ext = "mp4" if is_vid else infer_ext_from_mime_or_url(m_url, fallback="jpg")
                suffix = f"_{idx}" if len(all_media) > 1 else ""
                fname = f"{base_title}{suffix}.{ext}"
                w, h = m_obj.get("width"), m_obj.get("height")
                res = f"{w}x{h}" if (w and h) else ext.upper()
                thumb = m_obj.get("thumbnail_url") or (m_url if kind == "image" else None)
                proxy = register_proxy_stream(
                    raw_url=m_url,
                    headers={"User-Agent": "Mozilla/5.0"},
                    filename=fname,
                    ext=ext,
                    media_kind=kind,
                    base_url=base_url,
                )
                extracted_items.append(
                    ExtractedMediaItem(
                        title=f"{base_title}{suffix}",
                        sanitized_filename=fname,
                        media_type=kind,
                        ext=ext,
                        resolution=res,
                        thumbnail=thumb,
                        direct_url=m_url,
                        server_stream_url=proxy,
                        http_headers={"User-Agent": "Mozilla/5.0"},
                    )
                )

            if not extracted_items:
                return None

            first = extracted_items[0]
            return ExtractResponse(
                success=True,
                title=base_title,
                sanitized_filename=first.sanitized_filename,
                uploader=author,
                platform="X (Twitter)",
                media_type=first.media_type,
                thumbnail=first.thumbnail,
                resolution=first.resolution if len(extracted_items) == 1 else f"{len(extracted_items)} وسائط",
                ext=first.ext,
                watermark_free=True,
                direct_url=first.direct_url,
                raw_cdn_url=first.direct_url,
                server_stream_url=first.server_stream_url or first.direct_url,
                http_headers=first.http_headers,
                items=extracted_items,
            )
    except Exception as exc:
        logger.warning("FxTwitter fallback error: %s", exc)
        return None


def try_extract_instagram_or_opengraph_images(target_url: str, base_url: str) -> ExtractResponse | None:
    """
    Fallback extractor for Instagram photo posts / Carousels (/p/<shortcode>/embed/captioned/),
    Pinterest image pins, and OpenGraph image/video pages when yt-dlp finds no video stream.
    """
    ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"
    headers = {"User-Agent": ua, "Accept-Language": "en-US,en;q=0.9,ar;q=0.8"}
    platform = detect_platform(target_url)

    try:
        with httpx.Client(follow_redirects=True, timeout=15.0) as client:
            # 1. Instagram public embed parser (handles single photos, reels, and carousels without login!)
            ig_match = re.search(r"instagram\.com/(?:[^/]+/)?(?:p|reel|tv)/([A-Za-z0-9_-]+)", target_url)
            if ig_match:
                shortcode = ig_match.group(1)
                embed_url = f"https://www.instagram.com/p/{shortcode}/embed/captioned/"
                eresp = client.get(embed_url, headers=headers)
                if eresp.status_code == 200:
                    page_html = eresp.text
                    media_pairs: list[tuple[MediaKind, str]] = []

                    # Check embedded JSON context first if present
                    for v_m in re.findall(r'"video_url"\s*:\s*"([^"]+)"', page_html):
                        clean_u = v_m.encode("utf-8").decode("unicode_escape").replace("\\/", "/")
                        if clean_u.startswith("http") and ("video", clean_u) not in media_pairs:
                            media_pairs.append(("video", clean_u))

                    # Carousel / Main EmbeddedMediaImage tags
                    for img_m in re.findall(r'class="EmbeddedMediaImage"[^>]+src="([^"]+)"', page_html):
                        clean_u = html_lib.unescape(img_m)
                        if clean_u.startswith("http") and ("image", clean_u) not in media_pairs:
                            media_pairs.append(("image", clean_u))

                    if not media_pairs:
                        for disp_m in re.findall(r'"display_url"\s*:\s*"([^"]+)"', page_html):
                            clean_u = disp_m.encode("utf-8").decode("unicode_escape").replace("\\/", "/")
                            if clean_u.startswith("http") and ("image", clean_u) not in media_pairs:
                                media_pairs.append(("image", clean_u))

                    if media_pairs:
                        cap_m = re.search(r'class="Caption"[^>]*>(.*?)</div>', page_html, flags=re.DOTALL)
                        raw_cap = re.sub(r"<[^>]+>", " ", cap_m.group(1)) if cap_m else f"Instagram_{shortcode}"
                        base_title = sanitize_filename(html_lib.unescape(raw_cap), max_length=70) or f"Instagram_{shortcode}"

                        items: list[ExtractedMediaItem] = []
                        for idx, (m_kind, m_url) in enumerate(media_pairs, start=1):
                            ext = "mp4" if m_kind == "video" else infer_ext_from_mime_or_url(m_url, fallback="jpg")
                            suffix = f"_{idx}" if len(media_pairs) > 1 else ""
                            fname = f"{base_title}{suffix}.{ext}"
                            proxy = register_proxy_stream(
                                raw_url=m_url,
                                headers={"User-Agent": ua, "Referer": "https://www.instagram.com/"},
                                filename=fname,
                                ext=ext,
                                media_kind=m_kind,
                                base_url=base_url,
                            )
                            items.append(
                                ExtractedMediaItem(
                                    title=f"{base_title}{suffix}",
                                    sanitized_filename=fname,
                                    media_type=m_kind,
                                    ext=ext,
                                    resolution="HD" if m_kind == "video" else "صورة أصلية",
                                    thumbnail=m_url if m_kind == "image" else None,
                                    direct_url=proxy,
                                    server_stream_url=proxy,
                                    http_headers={},
                                )
                            )

                        first = items[0]
                        return ExtractResponse(
                            success=True,
                            title=base_title,
                            sanitized_filename=first.sanitized_filename,
                            platform="Instagram",
                            media_type=first.media_type,
                            thumbnail=first.thumbnail,
                            resolution=first.resolution if len(items) == 1 else f"ألبوم ({len(items)} عناصر)",
                            ext=first.ext,
                            watermark_free=True,
                            direct_url=first.direct_url,
                            raw_cdn_url=media_pairs[0][1],
                            server_stream_url=first.direct_url,
                            http_headers={},
                            items=items,
                        )

            # 2. Pinterest / Generic OpenGraph Image & Video Parser
            resp = client.get(target_url, headers=headers)
            if resp.status_code >= 400:
                return None
            text = resp.text

            title_m = re.search(r'<meta[^>]+property=["\']og:title["\'][^>]+content=["\']([^"\']+)["\']', text, re.I)
            if not title_m:
                title_m = re.search(r"<title>(.*?)</title>", text, re.I | re.S)
            base_title = sanitize_filename(html_lib.unescape(title_m.group(1)) if title_m else f"{platform}_media")

            og_vid = re.search(r'<meta[^>]+property=["\']og:video(?::secure_url)?["\'][^>]+content=["\']([^"\']+)["\']', text, re.I)
            if og_vid:
                v_url = html_lib.unescape(og_vid.group(1))
                if v_url.startswith("http") and any(e in v_url.lower() for e in (".mp4", ".mov", "video")):
                    fname = f"{base_title}.mp4"
                    proxy = register_proxy_stream(v_url, headers, fname, "mp4", "video", base_url)
                    item = ExtractedMediaItem(
                        title=base_title,
                        sanitized_filename=fname,
                        media_type="video",
                        ext="mp4",
                        resolution="HD",
                        direct_url=proxy,
                        server_stream_url=proxy,
                    )
                    return ExtractResponse(
                        success=True,
                        title=base_title,
                        sanitized_filename=fname,
                        platform=platform,
                        media_type="video",
                        resolution="HD",
                        ext="mp4",
                        direct_url=proxy,
                        raw_cdn_url=v_url,
                        server_stream_url=proxy,
                        items=[item],
                    )

            # Pinterest highest-res originals or OpenGraph image
            pin_orig = re.findall(r"https://i\.pinimg\.com/originals/[A-Za-z0-9/_.-]+\.(?:jpg|jpeg|png|webp|gif)", text)
            img_url: str | None = pin_orig[0] if pin_orig else None
            if not img_url:
                og_img = re.search(r'<meta[^>]+(?:property|name)=["\'](?:og:image|twitter:image)["\'][^>]+content=["\']([^"\']+)["\']', text, re.I)
                if og_img:
                    img_url = html_lib.unescape(og_img.group(1))

            if img_url and img_url.startswith("http"):
                ext = infer_ext_from_mime_or_url(img_url, fallback="jpg")
                fname = f"{base_title}.{ext}"
                proxy = register_proxy_stream(img_url, headers, fname, ext, "image", base_url)
                item = ExtractedMediaItem(
                    title=base_title,
                    sanitized_filename=fname,
                    media_type="image",
                    ext=ext,
                    resolution="صورة عالية الدقة",
                    thumbnail=img_url,
                    direct_url=proxy,
                    server_stream_url=proxy,
                )
                return ExtractResponse(
                    success=True,
                    title=base_title,
                    sanitized_filename=fname,
                    platform=platform,
                    media_type="image",
                    thumbnail=img_url,
                    resolution="صورة عالية الدقة",
                    ext=ext,
                    direct_url=proxy,
                    raw_cdn_url=img_url,
                    server_stream_url=proxy,
                    items=[item],
                )
    except Exception as exc:
        logger.debug("OpenGraph/Instagram image fallback failed for %s: %s", target_url, exc)

    return None


# MARK: - Endpoints

@app.get("/api/health")
def health_check() -> dict[str, Any]:
    ffmpeg_path = ensure_ffmpeg_in_path()
    return {
        "status": "ok",
        "service": "Idarat Al-Malafat Universal Media Extractor",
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


def resolve_public_base_url(request: Request) -> str:
    forwarded_proto = request.headers.get("x-forwarded-proto", "").split(",")[0].strip()
    forwarded_host = (
        request.headers.get("x-forwarded-host", "").split(",")[0].strip()
        or request.headers.get("host", "").strip()
    )
    if forwarded_proto and forwarded_host:
        return f"{forwarded_proto}://{forwarded_host}".rstrip("/")
    return str(request.base_url).rstrip("/")


@app.post("/api/extract", response_model=ExtractResponse)
def extract_media(payload: ExtractRequest, request: Request) -> ExtractResponse:
    target_url = payload.url.strip()
    logger.info(
        "Extract request from %s for URL: %s (mode=%s)",
        request.client.host if request.client else "client",
        target_url,
        payload.media_type,
    )
    if not target_url.startswith(("http://", "https://")):
        raise HTTPException(status_code=400, detail="يرجى إدخال رابط صالح يبدأ بـ http أو https.")

    prune_stream_cache()
    base_url = resolve_public_base_url(request)
    parsed_host = (urlparse(target_url).hostname or "").lower()
    url_ext = Path(unquote(urlparse(target_url).path)).suffix.lower().lstrip(".")

    # 1. Fast path for obvious direct files (PDF, ZIP, JPG, PNG, MP4, MP3, etc.)
    is_known_social = any(host_matches_domain(parsed_host, d) for d in KNOWN_YTDLP_DOMAINS) or ".pinterest." in parsed_host
    if url_ext in DIRECT_FILE_EXTS or not is_known_social:
        direct_res = try_inspect_direct_file(target_url, base_url)
        if direct_res is not None:
            logger.info("Resolved direct file '%s' (%s)", direct_res.sanitized_filename, direct_res.media_type)
            return direct_res

    # 2. X / Twitter tweets with single or multiple photos (check FxTwitter if tweet has photos/carousel!)
    if payload.media_type != "audio" and any(d in parsed_host for d in ("x.com", "twitter.com")):
        fx_res = try_extract_x_twitter_api(target_url, base_url)
        if fx_res is not None and (len(fx_res.items) > 1 or fx_res.media_type == "image"):
            logger.info("Resolved X/Twitter post via FxTwitter (%d items)", len(fx_res.items))
            return fx_res

    # 3. Universal yt-dlp extraction (YouTube, TikTok, Instagram, X, Facebook, Snapchat, Pinterest, 1000+ sites)
    requested_mode: Literal["video", "audio"] = "audio" if payload.media_type == "audio" else "video"
    ydl_opts = build_ydl_opts(target_url)

    try:
        with yt_dlp.YoutubeDL(ydl_opts) as ydl:
            raw_info = ydl.extract_info(target_url, download=False)
            if not raw_info:
                raise yt_dlp.utils.DownloadError("Empty info returned")

            cookie_header = extract_cookie_header(ydl)

            entries: list[dict[str, Any]]
            if "entries" in raw_info and raw_info["entries"]:
                entries = [e for e in raw_info["entries"] if e]
            else:
                entries = [raw_info]

            if not entries:
                raise yt_dlp.utils.DownloadError("Playlist/Carousel had no playable entries")

            extracted_items: list[ExtractedMediaItem] = []
            first_formats: list[FormatOption] = []
            first_raw_cdn: str | None = None
            first_wm_free = True
            first_duration: float | None = None
            first_uploader: str | None = None
            platform = detect_platform(target_url, entries[0].get("extractor_key") or raw_info.get("extractor_key"))

            for idx, entry in enumerate(entries, start=1):
                entry_url = str(entry.get("webpage_url") or target_url)
                raw_title = str(entry.get("title") or raw_info.get("title") or f"{platform}_{idx}").strip()
                clean_base = sanitize_filename(raw_title)
                if len(entries) > 1:
                    clean_base = f"{clean_base}_{idx}"

                # Handle image entries returned directly by yt-dlp (e.g., carousel image slide)
                entry_ext_raw = str(entry.get("ext") or "").lower()
                if entry_ext_raw in IMAGE_EXTS and entry.get("url"):
                    img_u = str(entry["url"])
                    fname = f"{clean_base}.{entry_ext_raw}"
                    proxy_u = register_proxy_stream(img_u, {}, fname, entry_ext_raw, "image", base_url)
                    extracted_items.append(
                        ExtractedMediaItem(
                            title=clean_base,
                            sanitized_filename=fname,
                            media_type="image",
                            ext=entry_ext_raw,
                            resolution="صورة أصلية",
                            thumbnail=img_u,
                            direct_url=proxy_u,
                            server_stream_url=proxy_u,
                        )
                    )
                    continue

                chosen_fmt, fmt_options = select_best_format(
                    info=entry,
                    media_type=requested_mode,
                    preferred_quality=payload.preferred_quality,
                )
                if idx == 1:
                    first_formats = fmt_options[:15]
                    first_wm_free = not is_watermarked_format(chosen_fmt)
                    first_duration = float(entry["duration"]) if isinstance(entry.get("duration"), (int, float)) else None
                    first_uploader = entry.get("uploader") or entry.get("channel") or raw_info.get("uploader")

                raw_headers: dict[str, Any] = {}
                raw_headers.update(entry.get("http_headers") or {})
                raw_headers.update(chosen_fmt.get("http_headers") or {})
                headers = {str(k): str(v) for k, v in raw_headers.items() if v}
                if cookie_header and "Cookie" not in headers:
                    headers["Cookie"] = cookie_header

                needs_mux, res_label = should_use_ffmpeg_server_mux(
                    info=entry,
                    chosen_fmt=chosen_fmt,
                    requested_mode=requested_mode,
                    audio_format=payload.audio_format,
                    preferred_quality=payload.preferred_quality,
                )

                if requested_mode == "audio":
                    final_kind: MediaKind = "audio"
                    ext = payload.audio_format if needs_mux else str(chosen_fmt.get("ext") or payload.audio_format).lower()
                else:
                    chosen_ext = str(chosen_fmt.get("ext") or "mp4").lower()
                    final_kind = classify_media_kind(chosen_ext)
                    if final_kind == "video":
                        ext = "mp4" if needs_mux else (chosen_ext if chosen_ext in ("mp4", "mov", "m4v") else "mp4")
                    else:
                        ext = chosen_ext

                fname = f"{clean_base}.{ext}"
                filesize_raw = chosen_fmt.get("filesize") or chosen_fmt.get("filesize_approx") or entry.get("filesize")
                filesize = None if needs_mux else (int(filesize_raw) if isinstance(filesize_raw, (int, float)) else None)

                raw_cdn_url = str(chosen_fmt["url"])
                if idx == 1:
                    first_raw_cdn = raw_cdn_url

                stream_params = (
                    f"url={quote(entry_url, safe='')}"
                    f"&media_type={requested_mode}"
                    f"&audio_format={payload.audio_format}"
                    f"&quality={quote(payload.preferred_quality, safe='')}"
                )
                if len(entries) > 1:
                    stream_params += f"&playlist_index={idx}"
                server_stream_url = f"{base_url}/api/server-download?{stream_params}"

                proxy_stream_url = register_proxy_stream(
                    raw_url=raw_cdn_url,
                    headers=headers,
                    filename=fname,
                    ext=ext,
                    media_kind=final_kind,
                    base_url=base_url,
                    filesize=filesize,
                )

                if needs_mux:
                    primary_url = server_stream_url
                    client_headers: dict[str, str] = {}
                elif ("Cookie" in headers) or (platform in ("TikTok", "Instagram", "Facebook", "Pinterest")):
                    primary_url = proxy_stream_url
                    client_headers = {}
                else:
                    primary_url = raw_cdn_url
                    client_headers = headers

                extracted_items.append(
                    ExtractedMediaItem(
                        title=clean_base,
                        sanitized_filename=fname,
                        media_type=final_kind,
                        ext=ext,
                        resolution=res_label,
                        filesize=filesize,
                        thumbnail=entry.get("thumbnail") or raw_info.get("thumbnail"),
                        direct_url=primary_url,
                        server_stream_url=server_stream_url,
                        http_headers=client_headers,
                    )
                )

            first_item = extracted_items[0]
            overall_title = sanitize_filename(str(raw_info.get("title") or first_item.title))
            logger.info(
                "Extracted '%s' [%s] kind=%s ext=%s items=%d res=%s",
                overall_title[:45],
                platform,
                first_item.media_type,
                first_item.ext,
                len(extracted_items),
                first_item.resolution,
            )

            return ExtractResponse(
                success=True,
                title=overall_title,
                sanitized_filename=first_item.sanitized_filename,
                uploader=first_uploader,
                platform=platform,
                media_type=first_item.media_type,
                duration=first_duration,
                thumbnail=first_item.thumbnail,
                resolution=first_item.resolution if len(extracted_items) == 1 else f"ألبوم ({len(extracted_items)} عناصر)",
                ext=first_item.ext,
                filesize=first_item.filesize,
                watermark_free=first_wm_free,
                direct_url=first_item.direct_url,
                raw_cdn_url=first_raw_cdn,
                server_stream_url=first_item.server_stream_url or first_item.direct_url,
                http_headers=first_item.http_headers,
                formats=first_formats,
                items=extracted_items,
            )

    except Exception as ydl_exc:
        logger.info("yt-dlp did not extract video for %s (%s); trying image/carousel/direct fallbacks", target_url, ydl_exc)

        # Fallback A: X/Twitter FxTwitter API
        fx_res = try_extract_x_twitter_api(target_url, base_url)
        if fx_res is not None:
            return fx_res

        # Fallback B: Instagram Photo/Carousel embed, Pinterest Originals, or OpenGraph media
        og_res = try_extract_instagram_or_opengraph_images(target_url, base_url)
        if og_res is not None:
            return og_res

        # Fallback C: Direct non-HTML file download
        direct_res = try_inspect_direct_file(target_url, base_url)
        if direct_res is not None:
            return direct_res

        raise HTTPException(status_code=422, detail=f"تعذر استخراج الوسائط من هذا الرابط: {ydl_exc}") from ydl_exc


@app.get("/api/proxy-stream/{token}")
async def proxy_stream(token: str) -> StreamingResponse:
    entry = STREAM_CACHE.get(token)
    if not entry:
        raise HTTPException(status_code=404, detail="انتهت صلاحية رابط البث المؤقت، أعد المحاولة.")

    target_url = entry["url"]
    headers = dict(entry.get("headers") or {})
    ext = entry.get("ext", "mp4")
    kind = entry.get("media_type", "video")

    if kind == "image":
        media_mime = f"image/{'jpeg' if ext == 'jpg' else ext}"
    elif kind == "audio":
        media_mime = "audio/mp4" if ext == "m4a" else ("audio/mpeg" if ext == "mp3" else f"audio/{ext}")
    elif kind == "video":
        media_mime = "video/quicktime" if ext == "mov" else "video/mp4"
    else:
        media_mime = mimetypes.guess_type(f"file.{ext}")[0] or "application/octet-stream"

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


def ensure_ios_photos_h264_mp4(file_path: Path, ffmpeg_exe: str | None) -> Path:
    """
    Guarantees the downloaded video is an iOS Photos-compatible MP4 (H.264/HEVC + AAC with faststart).
    If yt-dlp merged VP9/AV1 into .mp4 or .webm, transcodes cleanly via libx264 + aac.
    """
    if not ffmpeg_exe or not file_path.exists():
        return file_path

    # Probe video codec quickly using ffmpeg -i stderr
    probe = subprocess.run(
        [ffmpeg_exe, "-hide_banner", "-i", str(file_path)],
        capture_output=True,
        text=True,
        timeout=15,
        check=False,
    )
    stderr_lower = probe.stderr.lower()
    has_ios_video = ("Video: h264" in probe.stderr) or ("video: h264" in stderr_lower) or ("video: hevc" in stderr_lower)
    is_mp4_container = file_path.suffix.lower() in (".mp4", ".mov", ".m4v")

    if has_ios_video and is_mp4_container:
        return file_path

    converted_path = file_path.with_name(f"{file_path.stem}_ios.mp4")
    logger.info("Transcoding %s to iOS Photos-compatible H.264/AAC MP4...", file_path.name)
    cmd = [
        ffmpeg_exe,
        "-y",
        "-i", str(file_path),
        "-c:v", "libx264",
        "-preset", "veryfast",
        "-crf", "21",
        "-pix_fmt", "yuv420p",
        "-c:a", "aac",
        "-b:a", "192k",
        "-movflags", "+faststart",
        str(converted_path),
    ]
    res = subprocess.run(cmd, capture_output=True, text=True, timeout=300, check=False)
    if res.returncode == 0 and converted_path.exists() and converted_path.stat().st_size > 0:
        _cleanup_file(file_path)
        return converted_path
    return file_path


@app.get("/api/server-download")
def server_download(
    background_tasks: BackgroundTasks,
    url: str = Query(..., description="Original media URL"),
    media_type: Literal["video", "audio"] = Query(default="video"),
    audio_format: Literal["m4a", "mp3"] = Query(default="m4a"),
    quality: str = Query(default="best"),
    playlist_index: int | None = Query(default=None),
) -> FileResponse:
    job_id = uuid.uuid4().hex[:12]
    outtmpl = str(TEMP_DOWNLOAD_DIR / f"{job_id}.%(ext)s")
    ffmpeg_exe = ensure_ffmpeg_in_path()
    has_ffmpeg = ffmpeg_exe is not None

    ydl_opts = build_ydl_opts(url)
    ydl_opts["outtmpl"] = outtmpl
    if playlist_index is not None:
        ydl_opts["playlist_items"] = str(playlist_index)

    if media_type == "audio":
        if has_ffmpeg:
            ydl_opts["format"] = "bestaudio[ext=m4a]/bestaudio/best"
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
            # Strongly prefer native H.264 (avc1) + AAC (mp4a) so FFmpeg merges losslessly in <1s for iOS Photos!
            ydl_opts["format"] = (
                f"bestvideo[vcodec^=avc1][ext=mp4]{height_filter}+bestaudio[acodec^=mp4a]/"
                f"bestvideo[vcodec^=avc1]{height_filter}+bestaudio/"
                f"best[vcodec^=avc1][ext=mp4]{height_filter}/"
                f"bestvideo{height_filter}+bestaudio/"
                f"best[ext=mp4]{height_filter}/best{height_filter}"
            )
            ydl_opts["merge_output_format"] = "mp4"
            ydl_opts["postprocessor_args"] = {"merger": ["-movflags", "+faststart"]}
        else:
            ydl_opts["format"] = f"best[ext=mp4]{height_filter}/best{height_filter}"

    try:
        with yt_dlp.YoutubeDL(ydl_opts) as ydl:
            info = ydl.extract_info(url, download=True)
            if "entries" in info and info["entries"]:
                entries = [e for e in info["entries"] if e]
                info = entries[0] if entries else info
            title = sanitize_filename(str(info.get("title") or "media"))
    except Exception as exc:
        raise HTTPException(status_code=422, detail=f"فشل التحميل عبر الخادم: {exc}") from exc

    matches = list(TEMP_DOWNLOAD_DIR.glob(f"{job_id}.*"))
    if not matches:
        raise HTTPException(status_code=500, detail="لم يتم إيجاد الملف المستخرج على الخادم.")

    downloaded_path = matches[0]
    if media_type == "video":
        downloaded_path = ensure_ios_photos_h264_mp4(downloaded_path, ffmpeg_exe)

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
