"""Build distributable media without original camera, identity or location metadata."""
import io
import re
import struct
import subprocess
import sys
from pathlib import Path
import wave


class PrivacyUnavailable(RuntimeError):
    pass


class InvalidMedia(ValueError):
    pass


def _normalise_orientation(data, mime):
    try:
        from PIL import Image, ImageOps
    except ImportError as exc:
        raise PrivacyUnavailable("Image decoder required to normalize EXIF orientation") from exc
    with Image.open(io.BytesIO(data)) as image:
        if image.getexif().get(274, 1) not in range(2, 9):
            return None
        upright = ImageOps.exif_transpose(image)
        if mime == "image/jpeg":
            upright = upright.convert("RGB")
        elif upright.mode == "P":
            upright = upright.convert("RGBA" if "transparency" in upright.info else "RGB")
        upright.info.clear()
        limit = 4 * 1024 * 1024
        for quality in (92, 80, 65, 50):
            dest = io.BytesIO()
            if mime == "image/png":
                upright.save(dest, format="PNG", compress_level=7)
            else:
                upright.save(dest, format="JPEG", quality=quality)
            if dest.tell() <= limit:
                return dest.getvalue()
            # Retain display orientation and alpha within the public image limit.
            factor = min(0.89, (limit / dest.tell()) ** 0.5)
            upright = upright.resize((max(1, int(upright.width*factor)), max(1, int(upright.height*factor))), Image.Resampling.LANCZOS)
        raise InvalidMedia("Oriented image exceeds the supported size")


def _png(data):
    if not data.startswith(b"\x89PNG\r\n\x1a\n"):
        raise InvalidMedia("Invalid PNG")
    # Unknown/private chunks, textual keys, embedded profiles and provenance
    # containers are deliberately excluded. Animation control contains no text.
    pixel_chunks = {b"IHDR", b"PLTE", b"IDAT", b"IEND", b"tRNS", b"acTL", b"fcTL", b"fdAT"}
    color_chunks = {b"sRGB": 1, b"gAMA": 4, b"cHRM": 32, b"pHYs": 9}
    offset, parts, dirty, exif = 8, [data[:8]], False, False
    while offset + 12 <= len(data):
        size, kind = struct.unpack_from(">I4s", data, offset)
        end = offset + 12 + size
        if end > len(data):
            raise InvalidMedia("Truncated PNG chunk")
        if kind in pixel_chunks or color_chunks.get(kind) == size:
            parts.append(data[offset:end])
        else:
            dirty = True
            exif |= kind == b"eXIf"
        offset = end
        if kind == b"IEND":
            if exif:
                upright = _normalise_orientation(data, "image/png")
                if upright is not None:
                    return upright
            return b"".join(parts) if dirty or offset != len(data) else data
    raise InvalidMedia("Missing PNG terminator")


def _jpeg(data):
    if not data.startswith(b"\xff\xd8"):
        raise InvalidMedia("Invalid JPEG")
    pos, parts, dirty, exif = 2, [data[:2]], False, False
    while pos < len(data):
        start = pos
        if data[pos] != 255:
            raise InvalidMedia("Invalid JPEG marker")
        while pos < len(data) and data[pos] == 255:
            pos += 1
        if pos >= len(data):
            break
        marker = data[pos]
        pos += 1
        if marker == 0xd9:
            parts.append(b"\xff\xd9")
            if exif:
                upright = _normalise_orientation(data, "image/jpeg")
                if upright is not None:
                    return upright
            return b"".join(parts) if dirty or pos != len(data) else data
        if pos + 2 > len(data):
            break
        size = int.from_bytes(data[pos:pos+2], "big")
        end = pos + size
        if size < 2 or end > len(data):
            raise InvalidMedia("Truncated JPEG segment")
        if 0xe0 <= marker <= 0xef or marker == 0xfe:
            payload = data[pos+2:end]
            jfif = marker == 0xe0 and len(payload) == 14 and payload.startswith(b"JFIF\0") and payload[-2:] == b"\0\0"
            adobe = marker == 0xee and len(payload) == 12 and payload.startswith(b"Adobe") and payload[-1] <= 2
            if jfif or adobe:
                parts.append(data[start:end])
            else:
                dirty = True
                exif |= marker == 0xe1 and payload.startswith(b"Exif\0\0")
        else:
            parts.append(data[start:end])
        pos = end
        if marker == 0xda:
            # Progressive JPEG contains multiple scans. Metadata can sit between
            # them, so find the next unescaped non-restart marker in every scan.
            while True:
                mark = data.find(b"\xff", pos)
                if mark < 0:
                    raise InvalidMedia("Truncated JPEG scan")
                pos = mark + 1
                while pos < len(data) and data[pos] == 255:
                    pos += 1
                if pos >= len(data):
                    raise InvalidMedia("Truncated JPEG scan")
                if data[pos] == 0 or 0xd0 <= data[pos] <= 0xd7:
                    pos += 1
                    continue
                parts.append(data[end:mark])
                pos = mark
                break
    raise InvalidMedia("Missing JPEG terminator")


def _wav(data):
    with wave.open(io.BytesIO(data), "rb") as src:
        dest = io.BytesIO()
        with wave.open(dest, "wb") as out:
            out.setparams(src.getparams())
            out.writeframes(src.readframes(src.getnframes()))
    return dest.getvalue()


def _atoms(data, start, end):
    while start + 8 <= end:
        size, kind = struct.unpack_from(">I4s", data, start)
        header = 8
        if size == 1:
            if start + 16 > end:
                break
            size = struct.unpack_from(">Q", data, start + 8)[0]
            header = 16
        elif not size:
            size = end - start
        if size < header or size > end - start:
            break
        yield kind, start + header, start + size
        start += size


def _video_matrix(data):
    for kind, start, end in _atoms(data, 0, len(data)):
        if kind != b"moov":
            continue
        for kind, start, end in _atoms(data, start, end):
            if kind != b"trak":
                continue
            matrix = None
            video = False
            for kind, a, b in _atoms(data, start, end):
                if kind == b"mdia":
                    video = any(k == b"hdlr" and data[s+8:s+12] == b"vide" for k, s, _ in _atoms(data, a, b))
                if kind == b"tkhd" and b - a >= 84:
                    offset = a + (52 if data[a] == 1 else 40)
                    if offset + 44 <= b:
                        matrix = offset
            if video and matrix is not None:
                return matrix
    return None


def _retain_video_orientation(source, clean):
    old, new = _video_matrix(source), _video_matrix(clean)
    if old is None or new is None:
        return clean
    a,b,u,c,d,v,x,y,w,width,height = struct.unpack_from(">9i2I", source, old)
    unit = 1 << 16
    if (u or v or w != 1 << 30 or a*a+b*b != unit*unit or c*c+d*d != unit*unit
            or a*c+b*d != 0 or any(n not in {-unit, 0, unit} for n in (a,b,c,d))):
        return clean
    # Keep only quarter-turns and flips; position comes exclusively from frame geometry.
    x = (-min(0, a*width) - min(0, c*height)) // unit if x else 0
    y = (-min(0, b*width) - min(0, d*height)) // unit if y else 0
    if max(x,y) >= 1 << 31:
        return clean
    return clean[:new] + struct.pack(">9i", a,b,0,c,d,0,x,y,1 << 30) + clean[new+36:]


def _public_sei(nal, header):
    # Camera vendors can embed acquisition/location records in private SEI.
    # Keep standard picture timing, HDR and recognized caption data.
    rbsp = nal[header:].replace(b"\x00\x00\x03", b"\x00\x00")
    pos, kept, changed = 0, [], False
    while pos < len(rbsp) and not (pos == len(rbsp)-1 and rbsp[pos] == 128):
        start, kind, size = pos, 0, 0
        while pos < len(rbsp) and rbsp[pos] == 255:
            kind += 255
            pos += 1
        if pos >= len(rbsp):
            raise InvalidMedia("Truncated SEI type")
        kind += rbsp[pos]
        pos += 1
        while pos < len(rbsp) and rbsp[pos] == 255:
            size += 255
            pos += 1
        if pos >= len(rbsp):
            raise InvalidMedia("Truncated SEI length")
        size += rbsp[pos]
        pos += 1
        end = pos + size
        if end > len(rbsp):
            raise InvalidMedia("Truncated SEI")
        technical = kind in (0,1,6,45,47,129,130,131,132,137,144,147,148)
        registered = kind == 4 and rbsp[pos:end].startswith((b"\xb5\x00\x31GA94\x03", b"\xb5\x00\x3c\x00\x01\x04"))
        if technical or registered:
            kept.append(rbsp[start:end])
        else:
            changed = True
        pos = end
    if not changed:
        return nal
    if not kept:
        return b""
    escaped = bytearray(nal[:header])
    zeros = 0
    for value in b"".join(kept) + b"\x80":
        if zeros == 2 and value <= 3:
            escaped.append(3)
            zeros = 0
        escaped.append(value)
        zeros = zeros + 1 if value == 0 else 0
    return bytes(escaped)


def _video_packet(data, codec, width):
    pos, parts, changed = 0, [], False
    while pos < len(data):
        if pos + width > len(data):
            raise InvalidMedia("Invalid video sample")
        size = int.from_bytes(data[pos:pos+width], "big")
        start, end = pos + width, pos + width + size
        if size < (2 if codec == "hevc" else 1) or end > len(data):
            raise InvalidMedia("Invalid video sample length")
        kind = (data[start] >> 1) & 63 if codec == "hevc" else data[start] & 31
        private = kind in (39,40) if codec == "hevc" else kind == 6
        if private:
            source = data[start:end]
            clean = _public_sei(source, 2 if codec == "hevc" else 1)
            if clean != source:
                changed = True
                if clean:
                    parts.extend((len(clean).to_bytes(width, "big"), clean))
            else:
                parts.append(data[pos:end])
        else:
            parts.append(data[pos:end])
        pos = end
    return b"".join(parts) if changed else data


def _video_config(config, codec):
    # Packet filters do not touch the out-of-band decoder configuration.
    # Keep only picture/sequence parameter sets, discard non-picture SEI and
    # trailing authoring-tool data. Length prefixes are part of ISO BMFF.
    if codec not in ("h264", "hevc") or not config or config[0] != 1:
        raise InvalidMedia("Missing movie decoder configuration")
    if codec == "hevc":
        if len(config) < 23:
            raise InvalidMedia("Invalid HEVC configuration")
        pos, arrays = 23, []
        for _ in range(config[22]):
            if pos + 3 > len(config):
                raise InvalidMedia("Truncated HEVC array")
            start = pos
            kind, count = struct.unpack_from(">BH",config,pos)
            pos += 3
            permitted = []
            for _ in range(count):
                if pos + 2 > len(config):
                    raise InvalidMedia("Truncated HEVC NAL")
                size = struct.unpack_from(">H",config,pos)[0]
                pos += 2
                if size < 2 or pos + size > len(config) or ((config[pos] >> 1) & 63) != (kind & 63):
                    raise InvalidMedia("Invalid HEVC NAL")
                if kind & 63 in (39,40):
                    clean = _public_sei(config[pos:pos+size], 2)
                    if clean:
                        permitted.append(struct.pack(">H",len(clean)) + clean)
                pos += size
            if kind & 63 in (32,33,34):
                arrays.append(config[start:pos])
            elif permitted:
                arrays.append(struct.pack(">BH",kind,len(permitted)) + b"".join(permitted))
        return config[:22] + bytes([len(arrays)]) + b"".join(arrays)
    if len(config) < 7:
        raise InvalidMedia("Invalid AVC configuration")
    def ends_after(pos, count, allowed):
        for _ in range(count):
            if pos + 2 > len(config):
                raise InvalidMedia("Truncated AVC parameter set")
            size = struct.unpack_from(">H",config,pos)[0]
            pos += 2
            if not size or pos + size > len(config) or config[pos] & 31 not in allowed:
                raise InvalidMedia("Invalid AVC parameter set")
            pos += size
        return pos
    pos = ends_after(6, config[5] & 31, (7,15))
    if pos == len(config):
        raise InvalidMedia("Missing AVC picture parameter sets")
    pos = ends_after(pos+1, config[pos], (8,))
    if (config[1] in (100,110,122,144,44,83,86,118,128,138,139,134,135,244) and pos + 4 <= len(config)
            and config[pos] & 252 == 252 and config[pos+1] & 248 == 248 and config[pos+2] & 248 == 248):
        pos = ends_after(pos+4, config[pos+3], (13,))
    return config[:pos]


def _movie(data, mime):
    try:
        import av
    except ImportError as exc:
        raise PrivacyUnavailable("PyAV is required to strip movie and audio metadata") from exc
    dest = io.BytesIO()
    fmt = {"video/mp4": "mp4", "video/quicktime": "mov", "audio/mp4": "ipod"}[mime]
    # New container, no chapters, timed GPS tracks, covers, original format keys,
    # filenames, XMP, device tags, or C2PA signatures. Remux A/V without re-encoding.
    flags = {"enable_drefs": "0", "use_absolute_path": "0"}
    with av.open(io.BytesIO(data), format="mov", options=flags) as src, av.open(dest, "w", format=fmt) as out:
        streams, filters = {}, {}
        priming = re.fullmatch(r"\s*00000000 ([0-9A-Fa-f]{8}) [0-9A-Fa-f]{8} [0-9A-Fa-f]{16}(?: [0-9A-Fa-f]{8})*\s*", src.metadata.get("iTunSMPB", ""))
        skip = int(priming[1], 16) if priming and mime == "audio/mp4" else 0
        for stream in src.streams:
            if stream.type not in ("video", "audio") or stream.disposition & av.stream.Disposition.attached_pic:
                continue
            if stream.type == "video" and mime == "audio/mp4":
                continue
            target = out.add_stream_from_template(stream, opaque=True)
            target.metadata.clear()
            streams[stream.index] = target
            if stream.type == "video":
                codec = stream.codec_context.name
                config = _video_config(stream.codec_context.extradata, codec)
                target.codec_context.extradata = config
                length_index = 21 if codec == "hevc" else 4
                filters[stream.index] = codec, (config[length_index] & 3) + 1
        if not streams:
            raise InvalidMedia("No playable audio or video")
        for packet in src.demux():
            idx = packet.stream.index
            if idx not in streams or packet.dts is None:
                continue
            # Translate an Apple gapless-playback hint into timing. No original
            # tag or opaque bytes are copied into the new container.
            if skip and skip == packet.stream.start_time and packet.pts is not None:
                packet.pts -= skip
                packet.dts -= skip
            if idx in filters:
                original = bytes(packet)
                public = _video_packet(original, *filters[idx])
                if not public:
                    continue
                if public is not original:
                    sample = av.Packet(public)
                    sample.pts, sample.dts = packet.pts, packet.dts
                    sample.duration, sample.time_base = packet.duration, packet.time_base
                    sample.is_keyframe = packet.is_keyframe
                    packet = sample
            packet.stream = streams[idx]
            out.mux(packet)
    payload = dest.getvalue()
    if not payload:
        raise InvalidMedia("Empty movie")
    return _retain_video_orientation(data, payload) if mime.startswith("video/") else payload


def distributable(data, mime):
    try:
        if mime == "image/png":
            return _png(data)
        if mime == "image/jpeg":
            return _jpeg(data)
        if mime == "audio/wav":
            return _wav(data)
        if mime in ("audio/mp4", "video/mp4", "video/quicktime"):
            return _movie(data, mime)
    except PrivacyUnavailable:
        # Administrative commands may start in the system interpreter even when
        # the existing service runtime is installed. Reuse its pinned codecs.
        runtime = Path(__file__).resolve().parent / ".local" / "media-runtime"
        executable = runtime / "bin" / "python"
        if not executable.is_file() or Path(sys.prefix).resolve() == runtime.resolve():
            raise
        try:
            result = subprocess.run([str(executable), str(Path(__file__).resolve()), mime], input=data,
                                    capture_output=True, timeout=30)
        except (OSError, subprocess.TimeoutExpired) as exc:
            raise PrivacyUnavailable("Media privacy worker unavailable") from exc
        if result.returncode == 0:
            return result.stdout
        if result.returncode == 65:
            raise InvalidMedia("Could not prepare media")
        raise PrivacyUnavailable("Media privacy worker unavailable")
    except (ValueError, OSError, EOFError, wave.Error, struct.error) as exc:
        raise InvalidMedia("Could not prepare a metadata-safe copy") from exc
    raise InvalidMedia("Unsupported media format")


def migrate(connection):
    """One atomic upgrade. No listener opens before stored media is safe to serve."""
    from provenance import source_record
    if connection.execute("SELECT 1 FROM migrations WHERE name='media_privacy_v1'").fetchone():
        return
    connection.execute("PRAGMA secure_delete=ON")
    connection.execute("BEGIN IMMEDIATE")
    try:
        if connection.execute("SELECT 1 FROM migrations WHERE name='media_privacy_v1'").fetchone():
            connection.commit()
            return
        changed = False
        for table, key in (("images", "post"), ("video_posts", "post"), ("voice_comments", "comment"), ("thumbnails", "post")):
            mime_expr = "'image/jpeg'" if table == "thumbnails" else "mime"
            for identifier, mime, original in connection.execute(f"SELECT {key},{mime_expr},data FROM {table} WHERE data IS NOT NULL"):
                try:
                    clean = distributable(original, mime)
                except (PrivacyUnavailable, InvalidMedia) as exc:
                    raise RuntimeError(f"Media privacy migration stopped at {table} row {identifier}") from exc
                if table in ("images", "video_posts"):
                    record = connection.execute("SELECT label FROM media_labels WHERE post=?", (identifier,)).fetchone()
                    if record is None or record[0] != "ai_generated":
                        label, state = source_record(original, mime)
                        if label or record is None or record[0] is None:
                            connection.execute("""INSERT INTO media_labels(post,label,inspection) VALUES(?,?,?)
                                ON CONFLICT(post) DO UPDATE SET label=excluded.label,inspection=excluded.inspection""",
                                (identifier, label, state))
                            changed |= label is not None
                if clean == original:
                    continue
                connection.execute(f"UPDATE {table} SET data=? WHERE {key}=?", (clean,identifier))
                changed = True
        if changed:
            connection.execute("UPDATE state SET revision=revision+1 WHERE id=1")
        connection.execute("INSERT INTO migrations VALUES('media_privacy_v1')")
        connection.commit()
    except BaseException:
        connection.rollback()
        raise
    if changed:
        connection.execute("PRAGMA wal_checkpoint(TRUNCATE)")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit(64)
    try:
        contents = sys.stdin.buffer.read(24 * 1024 * 1024 + 1)
        if len(contents) > 24 * 1024 * 1024:
            raise InvalidMedia("Oversized media")
        sys.stdout.buffer.write(distributable(contents, sys.argv[1]))
    except InvalidMedia:
        raise SystemExit(65)
    except PrivacyUnavailable:
        raise SystemExit(78)
