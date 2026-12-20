"""Bounded local media validation, thumbnailing and read-range access."""
import base64
import binascii
import hashlib
import io
import json
import math
import platform
import re
import shutil
import subprocess
import threading
import wave
from dataclasses import dataclass
from pathlib import Path
from tempfile import TemporaryDirectory

from storage import ApiError, bad, media_from
from previews import thumbnail
from media_privacy import distributable, InvalidMedia, PrivacyUnavailable


VIDEO_LIMIT = 24*1024*1024
AUDIO_LIMIT = 4*1024*1024
_program_dir = None
_program_lock = threading.Lock()
_processing = threading.BoundedSemaphore(2)


def unavailable():
    raise ApiError(503,"media_unavailable","本地媒体处理服务暂不可用，请稍后重试。")


def decode(body, key, maximum):
    value = body.get(key)
    if not isinstance(value,str) or not value or len(value)>4*((maximum+2)//3):
        bad("媒体文件为空、编码无效或超出大小限制。")
    try:
        data = base64.b64decode(value,validate=True)
    except (ValueError,binascii.Error):
        bad("媒体编码无效。")
    if not data or len(data)>maximum:
        bad("媒体超出大小限制。")
    return data


def apple_reader():
    global _program_dir
    with _program_lock:
        if _program_dir is None:
            folder = TemporaryDirectory(prefix="catsdogs-reader-")
            exe = Path(folder.name)/"inspect-media"
            try:
                subprocess.run(["/usr/bin/swiftc","-suppress-warnings",str(Path(__file__).with_name("inspect_media.swift")),
                                "-o",str(exe)],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=90,check=True)
            except (OSError,subprocess.SubprocessError):
                folder.cleanup()
                unavailable()
            _program_dir = folder
    return str(Path(_program_dir.name)/"inspect-media")


def probe(path, mode, preview):
    if platform.system()=="Darwin":
        program = apple_reader()
        try:
            result = subprocess.run([program,mode,str(path),str(preview)],capture_output=True,timeout=12,check=True)
            return float(result.stdout)
        except (ValueError,OSError,subprocess.SubprocessError):
            bad("媒体无法解码，或格式、分辨率、时长不符合要求。")
    ffprobe,ffmpeg = shutil.which("ffprobe"),shutil.which("ffmpeg")
    if not ffprobe or not ffmpeg:
        unavailable()
    common = ["-v","error","-protocol_whitelist","file,pipe","-format_whitelist","mov"]
    try:
        result = subprocess.run([ffprobe,*common,"-show_streams","-show_format","-of","json",str(path)],
                                capture_output=True,timeout=10,check=True)
        info = json.loads(result.stdout)
        streams = [s for s in info["streams"] if s["codec_type"] in ("video","audio")]
        seconds = float(info["format"]["duration"])
        if not 0<seconds<=60:
            bad("媒体时长须在 60 秒以内。")
        if mode=="video":
            vids = [s for s in streams if s["codec_type"]=="video"]
            if len(vids)!=1 or vids[0]["codec_name"] not in ("h264","hevc"):
                bad("请选择 H.264 或 HEVC 视频。")
            w,h = vids[0]["width"],vids[0]["height"]
            if not 0<w<=4096 or not 0<h<=4096 or w*h>4096*2160:
                bad("视频分辨率过大。")
            args = ["-map","0:v:0","-frames:v","1","-vf","scale=720:720:force_original_aspect_ratio=decrease",str(preview)]
        else:
            if len(streams)!=1 or streams[0]["codec_name"]!="aac":
                bad("语音文件须为 AAC/M4A 或 PCM/WAV。")
            args = ["-map","0:a:0","-frames:a","1","-f","null","-"]
        subprocess.run([ffmpeg,"-nostdin",*common,"-i",str(path),*args],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,
                       timeout=12,check=True)
        return seconds
    except (KeyError,ValueError,OSError,subprocess.SubprocessError):
        bad("媒体无法解码。")


def audio_clip(data):
    if data.startswith(b"RIFF") and data[8:12]==b"WAVE":
        try:
            with wave.open(io.BytesIO(data),"rb") as wav:
                n,rate,channels,width=wav.getnframes(),wav.getframerate(),wav.getnchannels(),wav.getsampwidth()
                if wav.getcomptype()!="NONE" or not 1<=channels<=2 or width not in (1,2,3,4) or not 8000<=rate<=192000:
                    bad("WAV 须为单声道或双声道 PCM。")
                if not 0<n<=rate*60 or len(wav.readframes(n))!=n*channels*width:
                    bad("语音内容不完整或超过 60 秒。")
                return "audio/wav",n/rate,None
        except (wave.Error,EOFError):
            bad("WAV 语音格式无效。")
    return inspect_container(data,"audio")


def inspect_container(data, mode):
    if len(data)<24 or data[4:8]!=b"ftyp":
        bad("请上传 MP4/MOV 视频或 AAC/M4A 语音。")
    mime = "audio/mp4" if mode=="audio" else ("video/quicktime" if data[8:12]==b"qt  " else "video/mp4")
    with TemporaryDirectory(prefix="catsdogs-upload-") as tmp:
        source = Path(tmp)/("clip.m4a" if mode=="audio" else ("clip.mov" if mime=="video/quicktime" else "clip.mp4"))
        poster = Path(tmp)/"cover.jpg"
        source.write_bytes(data)
        seconds = probe(source,mode,poster)
        if not math.isfinite(seconds) or not 0<seconds<=60:
            bad("媒体时长须在 60 秒以内。")
        cover = poster.read_bytes() if mode=="video" and poster.exists() else None
        if mode=="video" and not cover:
            bad("无法读取视频首帧。")
        return mime,seconds,cover


@dataclass
class Upload:
    mime: str
    data: bytes
    duration: float = 0
    preview: bytes = None
    ai_label: str = None
    inspection: str = "untested"
    original_size: int = 0
    original_digest: bytes = b""


def prepare_upload(body, mode):
    if not _processing.acquire(timeout=8):
        raise ApiError(503,"media_busy","正在处理其他媒体，请稍后重试。")
    try:
        if mode=="audio":
            data = decode(body,"audioBase64",AUDIO_LIMIT)
            mime,seconds,_ = audio_clip(data)
            return Upload(mime,distributable(data,mime),seconds)
        if body.get("imageBase64") is not None and body.get("videoBase64") is not None:
            bad("一篇帖子可附一张图片或一个视频。")
        if body.get("videoBase64") is not None:
            data = decode(body,"videoBase64",VIDEO_LIMIT)
            mime,seconds,cover = inspect_container(data,"video")
        else:
            mime,data = media_from(body)
            try:
                seconds,cover = 0,thumbnail(data,mime,validate=True)
            except ValueError:
                bad("图片无法解码。")
            except RuntimeError:
                unavailable()
        from provenance import source_record
        label,status = source_record(data,mime)
        # Provenance belongs to the uploaded original. Only the sanitized
        # representation and a sanitized derivative may be persisted or delivered.
        safe = distributable(data,mime)
        cover = distributable(cover,"image/jpeg") if cover else None
        return Upload(mime,safe,seconds,cover,label,status,len(data),hashlib.sha256(data).digest())
    except PrivacyUnavailable:
        unavailable()
    except InvalidMedia:
        bad("媒体隐私信息无法安全清理，请重新导出后再试。")
    finally:
        _processing.release()


@dataclass
class MediaRange:
    mime: str
    data: bytes
    total: int
    start: int
    end: int
    partial: bool


def range_response(db, table, key, identifier, range_header, head):
    # All identifiers here are fixed application values, never request-controlled SQL.
    row = db.execute(f"SELECT mime,length(data) FROM {table} WHERE {key}=?",(identifier,)).fetchone()
    if row is None:
        from storage import missing
        missing()
    mime,total = row
    start,end = 0,total-1
    if range_header is not None:
        m = re.fullmatch(r"bytes=(\d{0,12})-(\d{0,12})",range_header)
        if not m or not any(m.groups()):
            raise RangeError(total)
        if m[1]:
            start = int(m[1])
            if m[2]:
                end = min(int(m[2]),end)
        else:
            start = max(0,total-int(m[2]))
        if start>end or start>=total:
            raise RangeError(total)
    data = b"" if head else db.execute(f"SELECT substr(data,?,?) FROM {table} WHERE {key}=?",
                                     (start+1,end-start+1,identifier)).fetchone()[0]
    return MediaRange(mime,data,total,start,end,range_header is not None)


class RangeError(ApiError):
    def __init__(self,total):
        super().__init__(416,"range_unavailable","请求的媒体片段不可用。")
        self.total = total
