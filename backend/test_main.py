from fastapi.testclient import TestClient

from main import (
    app,
    classify_media_kind,
    detect_platform,
    infer_ext_from_mime_or_url,
    is_ios_compatible_video,
    is_watermarked_format,
    sanitize_filename,
    select_best_format,
)

client = TestClient(app)


def test_health_endpoint():
    resp = client.get("/api/health")
    assert resp.status_code == 200
    data = resp.json()
    assert data["status"] == "ok"
    assert "yt_dlp_version" in data
    assert data["ffmpeg_installed"] is True


def test_sanitize_filename():
    raw = 'مقطع: تجربة / فيديو *جديد*؟ "HD" <2026>'
    cleaned = sanitize_filename(raw)
    assert "/" not in cleaned
    assert "*" not in cleaned
    assert ":" not in cleaned
    assert "مقطع" in cleaned


def test_detect_platform_universal():
    assert detect_platform("https://www.tiktok.com/@user/video/123") == "TikTok"
    assert detect_platform("https://vt.tiktok.com/ZSscdUnd2/") == "TikTok"
    assert detect_platform("https://www.instagram.com/reel/abc/") == "Instagram"
    assert detect_platform("https://x.com/user/status/123") == "X (Twitter)"
    assert detect_platform("https://youtu.be/dQw4w9WgXcQ") == "YouTube"
    assert detect_platform("https://www.facebook.com/watch/?v=123") == "Facebook"
    assert detect_platform("https://www.snapchat.com/spotlight/123") == "Snapchat"
    assert detect_platform("https://www.pinterest.com/pin/123456/") == "Pinterest"


def test_classify_media_kind_and_ext():
    assert classify_media_kind("mp4") == "video"
    assert classify_media_kind("jpg") == "image"
    assert classify_media_kind("png", "image/png") == "image"
    assert classify_media_kind("mp3") == "audio"
    assert classify_media_kind("m4a") == "audio"
    assert classify_media_kind("pdf", "application/pdf") == "document"
    assert classify_media_kind("zip", "application/zip") == "document"
    assert infer_ext_from_mime_or_url("https://example.com/doc", "application/pdf") == "pdf"


def test_watermark_filtering_prefers_clean_ios_mp4():
    fake_info = {
        "title": "Arlecchino Showcase",
        "formats": [
            {
                "format_id": "download_addr-watermark",
                "format_note": "watermarked",
                "ext": "mp4",
                "vcodec": "h264",
                "acodec": "mp4a",
                "width": 1080,
                "height": 1920,
                "tbr": 4500,
                "url": "https://cdn.example.com/watermarked.mp4",
            },
            {
                "format_id": "h264_1080p_clean",
                "format_note": "Direct video",
                "ext": "mp4",
                "vcodec": "avc1.64002a",
                "acodec": "mp4a.40.2",
                "width": 1080,
                "height": 1920,
                "tbr": 4200,
                "url": "https://cdn.example.com/clean_1080p.mp4",
            },
            {
                "format_id": "audio_m4a",
                "ext": "m4a",
                "vcodec": "none",
                "acodec": "mp4a.40.2",
                "abr": 128,
                "url": "https://cdn.example.com/audio.m4a",
            },
        ],
    }

    assert is_watermarked_format(fake_info["formats"][0]) is True
    assert is_watermarked_format(fake_info["formats"][1]) is False
    assert is_ios_compatible_video(fake_info["formats"][1]) is True

    chosen_video, opts = select_best_format(fake_info, media_type="video", preferred_quality="best")
    assert chosen_video["url"] == "https://cdn.example.com/clean_1080p.mp4"
    assert len(opts) == 3

    chosen_audio, _ = select_best_format(fake_info, media_type="audio", preferred_quality="best")
    assert chosen_audio["url"] == "https://cdn.example.com/audio.m4a"


def test_extract_rejects_invalid_scheme():
    resp = client.post("/api/extract", json={"url": "ftp://invalid.example.com/file.mp4"})
    assert resp.status_code == 400


def test_proxy_stream_404_on_unknown_token():
    resp = client.get("/api/proxy-stream/nonexistent_token")
    assert resp.status_code == 404
